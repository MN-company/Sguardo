import SwiftUI
import AppKit
import AVFoundation
import ApplicationServices
import GazeCore

private struct CameraDelivery: Sendable {
    let observation: Observation?
    let alternate: Observation?
    let captureTime: Double?
    let deliveredAt: Double
}

struct Tile: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let isEnabled: Bool
}

@MainActor final class Model: ObservableObject {
    let demo: Bool
    let shadow: Bool
    @Published private(set) var desktopActive = false
    @Published var desktopClicks = true
    @Published var desktopDwell = 0.9
    @Published private(set) var desktopProgress = 0.0
    private let desktop = DesktopControl()
    /// Opt-in, session-local observation of the experimental decoder. Never invokes select.
    @Published var compareDecoders = false {
        didSet { if oldValue != compareDecoders { resetShadowDecoder() } }
    }
    private var streamingDecoder = StreamingKeyDecoder()
    private var scienceDecoder = StreamingKeyDecoder(mode: .timeWeighted)
    private var scienceAnchor: Point?
    private var scienceCandidates = 0
    private var shadowSignature: [String] = []
    private var shadowGeneration: UInt64 = 0
    private var shadowAnchor: Point?
    private var shadowPreviousPoint: Point?
    private var shadowFrames = 0, shadowCandidates = 0, shadowBaseline = 0
    private var shadowMissing = 0
    private var shadowLastReport: Double?
    var pairedCollected: [Observation] = []
    var pairedCalibration = PairedTrackerCalibration()
    private var pairedProfile: PairedTrackerCalibration.Profile?
    private var pairedFitEpoch = UUID()
    private var pairedFitTask: Task<Void, Never>?
    private var pairedReliability = 0.0
    private var pairedFilter = AdaptiveFilter()
    private var fusedDecoder = StreamingKeyDecoder()
    private var pairedFrames = 0, fusedFrames = 0, fusedCandidates = 0
    let filterCutoff: Double
    var activeCalibrationProfile: CalibrationStore.Profile? {
        !shadow && filterCutoff == AdaptiveFilter.defaultCutoff ? camera.calibrationProfile : nil
    }
    private var frameFence = FrameFence()
    private var staleGenerationFrames = 0
    private func advanceFrameFence() { frameFence.advance(at: ProcessInfo.processInfo.systemUptime) }
    @Published var foreground = false { didSet { if foreground != oldValue { advanceFrameFence() } } }
    @Published var showDiagnostics = false
    @Published private(set) var diagnosticsLabel = "In attesa di fotogrammi…"
    private var diagnostics = TrackingDiagnostics()
    private var nextDiagnosticsRefresh = 0.0
    private var nextStatsLog = 0.0
    private var rawRecent = [Point]()
    private var peakDwellProgress = 0.0
    private var lastHoveredTile: String?
    let stats = StatsLogger()
    @Published var preferences = InteractionPreferences()
    @Published var text = "" { didSet { cachedSuggestions = nil } }
    @Published var status = "Avvio locale…"
    @Published var calibrationFailure: String?
    @Published var calibrationFailureRates: [Double] = []
    @Published var gaze: Point?
    @Published var sigma = 0.15
    @Published var progress = 0.0
    @Published var hover: String?
    /// Explicit readiness of the gaze mapping; see `Readiness`.
    @Published var readiness: Readiness = .needsCalibration
    @Published var page = "root" { didSet { if page != oldValue { advanceFrameFence() } } }
    /// True when automatic camera recovery gave up: the System page then shows a retry tile
    /// the gaze can actually reach, instead of a menu item that needs a mouse.
    @Published var showRetryTile = false

    /// The single authority on what the app is doing.
    ///
    /// Every boolean that used to describe the flow separately is now a *derived read* of this
    /// one value. They remain as computed properties so call sites keep working, but none can be
    /// set independently — which is what made "paused and moving at the same time" reachable, and
    /// then real. See `ActivityMachine`.
    @Published private(set) var machine = ActivityMachine(mapping: .unavailable)

    /// True while any calibration stage runs.
    var calibrating: Bool { machine.activity.isCalibration }
    /// The user asked for a break inside a calibration.
    var calibrationPaused: Bool { machine.isPaused }
    /// The saccade pass is running.
    var pursuitActive: Bool {
        if case .calibrating(.moving) = machine.activity { return true }
        return false
    }
    /// The standalone moving-target diagnostic is running.
    var motionActive: Bool {
        if case .motionCheck = machine.activity { return true }
        return false
    }
    /// The guided test is running.
    var guidedActive: Bool {
        if case .guidedTest = machine.activity { return true }
        return false
    }
    /// Pages that exist to repair a broken mapping, and must therefore work without one.
    var isRepairPage: Bool { page == "calibration" || page == "preferences" }

    /// True when the board is white: only during a calibration, and only if the setting says so.
    /// One predicate, because the background and the text colour were computed separately and a
    /// disagreement makes the text invisible.
    var usesWhiteBoard: Bool { calibrating && calibrationUsesWhiteBackground }

    /// The stage of the calibration in progress, for the status line.
    var calibrationStage: Activity.CalibrationStage? { machine.activity.stage }
    /// May the keyboard fire a key? One question, one place.
    var selectionAllowed: Bool { machine.allowsSelection }

    // MARK: - Transitions
    //
    // Every flow starts and ends through one of these. The flows used to set two flags by hand
    // (`motionActive = true; calibrating = true`), which is precisely how they could disagree.

    /// Starts a calibration, including the initial one. Refused while any flow owns the camera.
    @discardableResult
    func beginActivityCalibration() -> Bool {
        if desktopActive { stopDesktop(reason: "Calibrazione richiesta.") }
        let started = machine.startCalibration()
        if !started {
            DiagnosticLog.shared.info(.calibration, "activity_refused", [
                "requested": "calibration", "current": machine.activity.label
            ])
        }
        if started { advanceFrameFence(); invalidatePairedProfile() }
        return started
    }

    /// Enters a calibration stage, if a calibration is genuinely running.
    @discardableResult
    func enterCalibrationStage(_ stage: Activity.CalibrationStage) -> Bool {
        let previous = machine.activity.stage
        let entered = machine.enter(stage)
        if entered { frameFence.advanceForStageChange(from: previous, to: stage, at: ProcessInfo.processInfo.systemUptime) }
        return entered
    }

    /// Ends the calibration and states what the mapping is worth.
    func endCalibrationActivity(savedMappingAvailable: Bool) {
        advanceFrameFence()
        machine.endCalibration(savedMappingAvailable: savedMappingAvailable)
        syncMappingFromMachine()
    }

    /// The calibration succeeded.
    func finishCalibrationActivity() {
        advanceFrameFence()
        machine.finishCalibration()
        syncMappingFromMachine()
    }

    @discardableResult
    func beginMotionActivity() -> Bool { if desktopActive { return false }; let ok = machine.startMotionCheck(); if ok { advanceFrameFence() }; return ok }
    @discardableResult
    func beginGuidedActivity() -> Bool { if desktopActive { return false }; let ok = machine.startGuidedTest(); if ok { advanceFrameFence() }; return ok }
    func endActivity() { advanceFrameFence(); machine.endFlow() }

    /// Pauses or resumes a calibration; returns the stage to rebuild on resume.
    func pauseCalibrationActivity() -> Bool { let ok = machine.pauseCalibration(); if ok { advanceFrameFence() }; return ok }
    func resumeCalibrationActivity() -> Activity.CalibrationStage? { let stage = machine.resumeCalibration(); if stage != nil { advanceFrameFence() }; return stage }

    /// Keeps `readiness`, the legacy view of the mapping, in step with the machine.
    private func syncMappingFromMachine() {
        switch machine.mapping {
        case .ready: readiness = .ready
        case .unverified: readiness = .verifyingSaved
        case .unavailable: readiness = .needsCalibration
        }
    }

    /// Sets the mapping's worth from the machine's side, so `readiness` never drifts from it.
    func setMappingState(_ state: MappingState) {
        if state != .ready {
            if desktopActive { stopDesktop(reason: "Calibrazione da verificare.") }
            resetShadowDecoder(); invalidatePairedProfile()
        }
        machine.setMapping(state)
        syncMappingFromMachine()
    }

    @Published var target = Point(0.15, 0.2) {
        didSet {
            // Fixed calibration targets mark new sample epochs. A moving target must not
            // invalidate its own frame stream on every animation update.
            if target != oldValue && calibrating && !motionActive && !pursuitActive { advanceFrameFence() }
        }
    }
    @Published var calibrationMessage = "Guarda il punto. Non muovere intenzionalmente la testa."
    @Published var precision = "Non misurata"
    /// Explains, once, why a saved calibration was discarded.
    var pendingLoadNotice: String?
    @Published var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            advanceFrameFence()
            // Pause and resume reset the interaction state, whichever path triggered them
            // (Ctrl + <, the pause tile, a test). A stale anchor must never keep a key
            // blocked, and the resume must ask for a deliberate fixation.
            dwell.reset()
            isDwellLocked = dwell.locked
            magnet.reset()
            clearSelectionAnchor()
            progress = 0
            hover = nil
        }
    }
    @Published var isDwellLocked = true
    /// Calibration is running but the user asked for a break.
    ///
    /// Separate from `isPaused`, which belongs to the keyboard: a pause of the *keyboard* must
    /// not exist while calibrating (there is no keyboard), and a pause of a *calibration* must
    /// not leave the keyboard in a state it will resume into later.
    @Published private(set) var systemOneFast = false
    @Published var elapsed = 0.0
    @Published var calibrationProgress = 0.0
    let camera: Camera
    let insertion = TextInsertion()
    var calibration = Calibration(), dwell = Dwell()
    var filter: AdaptiveFilter
    var magnet = MagneticSnap()
    /// Magnetic pull strength while enabled; `0` disables the snap entirely.
    @Published private(set) var snapPull = 0.82
    @Published private(set) var snapEnabled = true
    /// White calibration background. See the comment on `boardBackground` in App.swift.
    @Published private(set) var calibrationUsesWhiteBackground = true
    /// Whether the keyboard spends a tile on sentence prediction.
    @Published private(set) var sentenceAssistEnabled = true
    /// Region last captured by the magnet; used by diagnostics.
    /// Key the magnet is currently holding, if any. Published so the board can show it.
    @Published private(set) var snappedRegion: Int?
    /// Measured tremor (normalised board units) while the gaze is stationary.
    @Published private(set) var tremor = 0.0
    /// Region chosen by the last activation, and where the gaze was when it fired.
    /// Release is measured from that point, so the user does not have to travel back to the
    /// neutral strip after every selection — a nudge to the next key is enough.
    /// What was chosen last, for the visual echo. `selectionToken` increments so choosing the
    /// same key twice still animates.
    @Published private(set) var lastSelectionEcho: String?
    @Published private(set) var selectionToken = 0
    private var lastSelectedTile: Int?
    private var lastSelectionPoint: Point?
    /// When the last tile fired. Used to expire the repeat block even if the gaze stays on
    /// the same tile, so a deliberate second use is never impossible.
    private var lastSelectionTime = 0.0
    /// Geometry of the key chosen by the last activation. Re-arming is measured against it:
    /// the raw gaze must actually leave that key, so a nudge inside the same key cannot
    /// fire it again, while leaving the key and coming back can (typing "pp" still works).
    var lastSelectionRegion: Region?
    /// Uncertainty actually fed to the dwell logic this frame.
    private var lastJitter = 0.0
    /// Clears the release anchor. Used when the meaning of "the last selection" changes
    /// (pause, resume, a new calibration) so a stale key cannot stay blocked.
    func clearSelectionAnchor() {
        lastSelectedTile = nil
        lastSelectionPoint = nil
        lastSelectionRegion = nil
    }

    /// Dwell duration the decision layer chose for the current fixation, shown in the UI.
    @Published private(set) var dwellDuration = 0.0
    /// Rolling session quality: tremor, missed selections and a fatigue state that makes the
    /// keyboard easier before the user starts making mistakes.
    @Published private(set) var sessionQuality = SessionQuality.Snapshot(
        tremor: 0, missRate: 0, secondsPerSelection: 0, samples: 0,
        recommendation: .normal, fatigueScale: 1)
    private var qualityTracker = SessionQuality()
    /// Pipeline health: four probes and the repair ladder that answers them.
    var health = HealthMonitor()
    var repairPlanner = RepairPlanner()
    var lastRepairAction: RepairAction?
    var lastRepairReport: HealthMonitor.Report?
    var lastRepairAt = 0.0
    /// Exact settings captured before a repair, used to undo it if it does not help.
    var repairSnapshot: RepairSnapshot?
    private var lastPersonalSave = 0.0
    private var lastRejectedLog = 0.0
    @Published var repairExhausted = false
    /// What the app learned about this person. Scalars and local words only; see
    /// `PersonalModel` for the exact contract.
    @Published var personal = PersonalModel()
    /// Reply-from-screen state; see ReplyFlow.swift.
    @Published var screenReplyStage: ScreenReplyStage = .none
    @Published var screenProposals: [String] = []
    var screenReading: ScreenContext.Reading?
    /// The in-flight screen-reading task, and the identifier of the request it belongs to.
    var screenReplyTask: Task<Void, Never>?
    var screenReplyRequest: UUID?

    enum ScreenReplyStage: Equatable {
        case none, reading, choosing, inserting
    }

    /// Short hint under the "Rispondi" tile: says what will happen and whether the on-device
    /// model is available, because that changes the quality a lot.
    var contextSuggestionHint: String {
        switch screenReplyStage {
        case .reading: return "Sto leggendo…"
        case .choosing: return "\(screenProposals.count) proposte pronte"
        default:
            return ScreenContext.modelAvailable
                ? "Legge lo schermo e propone una risposta"
                : "Legge lo schermo (modello Apple non disponibile)"
        }
    }

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        demo = arguments.contains("--demo")
        shadow = arguments.contains("--shadow") || arguments.contains("--dual-tracker-shadow")
        camera = Camera(arguments: arguments)
        if let index = arguments.firstIndex(of: "--pointer-filter"),
           arguments.indices.contains(index + 1) {
            switch arguments[index + 1] {
            case "stabile": filterCutoff = 0.35
            case "reattivo": filterCutoff = 0.75
            default: filterCutoff = AdaptiveFilter.defaultCutoff
            }
        } else {
            filterCutoff = AdaptiveFilter.defaultCutoff
        }
        filter = AdaptiveFilter(cutoff: filterCutoff)
        SguardoSettings.registerDefaults()
        personal = PersonalStore.load()
        let defaults = UserDefaults.standard
        snapEnabled = defaults.bool(forKey: SguardoSettings.snapEnabled)
        snapPull = min(1, max(0.2, defaults.double(forKey: SguardoSettings.snapPull)))
        sentenceAssistEnabled = defaults.bool(forKey: SguardoSettings.sentenceAssist)
        calibrationUsesWhiteBackground = defaults.bool(forKey: SguardoSettings.whiteCalibration)
        magnet = MagneticSnap(pull: snapEnabled ? snapPull : 0)
        preferences.comfort = defaults.bool(forKey: SguardoSettings.comfort)
        preferences.longerDwell = defaults.bool(forKey: SguardoSettings.longerDwell)
        preferences.preferLargeTargets = defaults.bool(forKey: SguardoSettings.largeTargets)
        showDiagnostics = defaults.bool(forKey: SguardoSettings.showTracking)
        contextSuggestionEnabled = !shadow && !demo && defaults.bool(forKey: SguardoSettings.contextSuggestion)
        compareDecoders = !demo && (shadow || arguments.contains("--compare-decoders"))
    }
    private let systemOne = SystemOneDecisionModel()
    var evidence = [[Double]]() { didSet { cachedSuggestions = nil } }
    var history = [(String, [[Double]])]()
    /// Undo/continue stack; see RecoveryStack. Replaces the text-only `history` for recovery.
    var recoveryStack = RecoveryStack()
    /// A proposed continuation of the draft, from the on-screen conversation.
    @Published var contextSuggestion: String?
    /// Whether the contextual completion is offered at all. Off by default: it needs Screen
    /// Recording, and nobody should be asked for that before they have used the app.
    @Published var contextSuggestionEnabled = false

    // Guided test state; see GuidedFlow.swift.
    /// True when the drift check is due and should be offered on the System page.
    @Published var driftAnchorDue = false
    @Published var guidedReport: ScienceTrial.Report?
    @Published var guidedTarget = Point(0.5, 0.5)
    @Published var scienceStage: ScienceTrial.Stage = .introduction
    @Published var scienceKeyCount = 4
    var scienceTrial: ScienceTrial?
    var scienceClock: Task<Void, Never>?
    /// Periodic drift anchoring: decides when to offer the two-point check.
    var driftSchedule = DriftSchedule()
    /// Private storage and bookkeeping for the contextual completion.
    var contextReadingStorage: String?
    var contextSourcePID: Int32?
    var completionTask: Task<Void, Never>?
    var completionRequest: UUID?
    var lastCompletionRequest: Date?
    var lastCompletionDraft: String?
    private var cachedSuggestions: [String]?
    var suggestedWords: [String] {
        if let cachedSuggestions { return cachedSuggestions }
        guard sentenceAssistEnabled else { cachedSuggestions = []; return [] }
        let context = SentenceAssist.context(for: text, partialWord: pending)
        let words = SentenceAssist.suggestions(evidence: evidence, context: context)
        cachedSuggestions = words
        return words
    }
    var selectedPair = 0
    let literalAlphabets: [String] = [
        "abcdefghijklmnopqrstuvwxyzàèéìòù",
        "ABCDEFGHIJKLMNOPQRSTUVWXYZÀÈÉÌÒÙ",
        "0123456789.,?!':;-_/()@+%&€ \n"
    ]
    var literalStack = [[String]]()
    var targets = [Point](), index = 0, stageStart: Double?, rows = [([Double], Point)](), collected = [Observation]()
    // Motion check state (see MotionFlow.swift).
    var motionSamples: [(time: Double, target: Point, reported: Point)] = []
    var motionStart: Double?
    @Published var motionResult: MotionCheck.Result?
    var validation = false
    var retriedValidationRegion: Int?
    /// Index of a single unreliable calibration fixation that was repeated once.
    var retriedFitPoint: Int?
    var validationFixations: [[Point]] = []
    var validationFeatures: [([Double], Point)] = []
    var layout: CalibrationQuality.Layout = .spacious
    var baseline = [Double]()
    /// Per-point trust from collection spread; feeds the robust fit.
    var rowWeights = [Double]()
    var rowSpreads = [Double]()
    var collectionPoseMode: Bool?
    var residualSelectionComplete = false
    var trainingRMSE: Double?
    /// Per-point: whether the fitted row carries a measured head pose. Parallel to `rows`.
    /// The Vision landmarks-only pass never measures one, so this is false for every row until
    /// the rectangles pass is enabled; the model records the fact and the frame guard refuses a
    /// frame whose pose availability differs, rather than comparing placeholder to placeholder.
    var rowPoseMeasured: [Bool] = []
    /// The calibration points kept for the transactional guard: an online update must not make
    /// the base mapping worse on the points it was fitted from.
    var anchorPoints: [(features: [Double], target: Point)] = []
    /// Learns the mapping from confirmed selections. See OnlineCalibration.
    var online = OnlineCalibration()
    /// Whether the online correction is used. Off by default: it changes behaviour over time,
    /// and that must be a choice.
    @Published private(set) var onlineCalibrationEnabled = false
    var calibrationRetry: Task<Void, Never>?
    var compactVerificationDeadline: Double?
    var recheckingSavedCalibration = false
    var driftTimeout: Task<Void, Never>?
    /// How many consecutive drift checks have been attempted in this session. A failed check
    /// retries once before the app asks for a full calibration.
    var driftAttempts = 0
    /// When a calibration was last restarted because the window geometry changed. See
    /// `handleWindowGeometryChange`: the white panel makes every calibration a geometry change.
    var lastCalibrationRestart = 0.0
    /// Fits performed in the current calibration. Bounded so a non-converging fit cannot loop:
    /// the log showed five fits in twenty seconds, each dropping one point, never reaching the
    /// verification. See `refitCalibration`.
    var fitAttempts = 0
    /// Frames refused because their pose availability disagreed with the fitted model
    /// (`pose_unmeasured`). With the rectangles pass off this stays at zero for a
    /// landmarks-only tracker; a rising count means the extractor and the model disagree,
    /// which is the signal for when the flag may (or must not) be turned on.
    var poseRefusedFrames = 0
    /// Throttles the "waiting for a retry" notice, so it does not churn the status line.
    var lastRetryNotice = 0.0
    /// Frames that arrived while a drift anchor was being collected. Distinguishes "the camera
    /// saw nothing" from "the eye was not settled enough": with no face this stays at zero and
    /// the failure is a camera or posture problem, not a measurement one.
    var driftFramesSeen = 0
    /// Frames rejected during a drift anchor, by reason, so a failed check can say why.
    var driftRejections: [String: Int] = [:]
    // Moving phase of calibration (see PursuitFlow).
    @Published var pursuitResult: MotionCheck.SaccadeResult?
    @Published var pursuitNote = ""
    var pursuitSamples: [(time: Double, target: Point, reported: Point)] = []
    var pursuitMotionSamples: [(time: Double, target: Point, reported: Point)] = []
    var pursuitStart: Double?
    /// When the moving pass began, on the wall clock. The dot's animation is driven by this and
    /// not by frame arrival, so a camera stall cannot freeze the stimulus.
    var pursuitStartedAt: Double = 0
    var pursuitFilter = AdaptiveFilter()
    var pursuitTimeout: Task<Void, Never>?
    var pursuitFramesSeen = 0
    /// The saccade pass replaced the circle: jumps measure latency without the eye's own lag.
    var useSaccadePass = false
    @Published var pursuitLatency: MotionCheck.SaccadeResult?
    /// Scalar applied to every prediction, from the measured gain. 1 = no correction.
    @Published var pursuitGainFactor = 1.0

    /// A dedicated smoother for the drift fixations.
    ///
    /// The check used to sample the raw mapping output, one frame at a time: a 6-7% noisy
    /// instrument asked to measure a 1-2% offset. Ten consecutive filtered frames describe a
    /// fixation; the raw samples describe the sensor. Kept separate from `filter` so a
    /// verification never perturbs the pointer state it is verifying.
    var driftFilter = AdaptiveFilter()
    var driftAnchor: Int?
    var driftSamples: [Point] = []
    /// Samples for each drift anchor in turn; three anchors are needed for the witness check.
    var driftAnchors: [[Point]] = []
    var firstAnchorSamples: [Point] = []
    /// Drift as a similarity transform (scale, rotation, translation), not a bare translation.
    /// Leaning back moves the prediction away from the screen centre; rolling the head swings
    /// the corners. A translation can express neither, and leaves an error that grows towards
    /// the edges of the screen — the "right in the middle, wrong at the sides" failure.
    var driftTransform = DriftTransform.identity
    /// Translation part only, kept for the status line and the existing checks.
    var driftOffset: Point { Point(driftTransform.tx, driftTransform.ty) }
    /// The measured part of the mapping error a linear model cannot express: a bilinear field
    /// of residuals sampled on the calibration lattice. Nil until a calibration produces one
    /// that beats its own held-out points.
    @Published var residualField: ResidualSurface?
    /// Why the field was accepted or refused, shown in the log and the settings screen.
    var residualFieldNote = ""
    var recent = [Point](), lastValid = 0.0, lastSample = 0.0, timer: Timer?, started = false
    var appChoices = [NSRunningApplication](), appOffset = 0
    var lastEvidence = [Double]()

    func start() {
        guard !started else { return }
        started = true
        if demo {
            calibration.error = 0.1
            status = "Demo con mouse o tastiera. Webcam e inserimento esterno disattivati."
            return
        }
        foreground = NSApp.isActive
        // Ask for Accessibility on first launch. It was only asked from the menu, so the app
        // could run for days without ever being able to write into another app, with no signal
        // beyond a line of text nobody had opened the menu to read.
        requestAccessibilityOnce()
        if let profile = activeCalibrationProfile, let saved = CalibrationStore.load(profile, expectedFingerprint: camera.profileFingerprint) {
            calibration = saved.calibration
            baseline = saved.baseline
            layout = saved.layout
            precision = saved.precision
            residualField = saved.residualField
            pursuitGainFactor = saved.pursuitGainFactor ?? 1
            trainingRMSE = saved.trainingRMSE
            // A saved profile is *unverified* until this session's geometry has checked it.
            setMappingState(.unverified)
            beginDriftCheck(checkingSavedCalibration: true)
            status = "Verifica rapida della calibrazione salvata."
            stats.log("calibration_loaded", ["layout": saved.layoutRaw, "fit_error": trainingRMSE ?? -1, "val_rmse": calibration.error])
        } else {
            // Say why the saved calibration is not being used. Silently recalibrating is
            // what makes people think the app forgot their setup for no reason.
            if let profile = activeCalibrationProfile {
                switch CalibrationStore.loadResult(profile, expectedFingerprint: camera.profileFingerprint) {
                case .failure(.oldVersion(let version)):
                    pendingLoadNotice = "La calibrazione salvata (versione \(version)) non è compatibile con questa build. Ricalibro."
                case .failure(.corrupt):
                    pendingLoadNotice = "La calibrazione salvata è danneggiata. Ricalibro."
                case .failure(.unreadable):
                    pendingLoadNotice = "Impossibile leggere la calibrazione salvata. Controlla i permessi."
                case .failure(.configurationChanged):
                    pendingLoadNotice = "Il tracker è configurato diversamente. Serve una nuova calibrazione."
                case .failure(.missing):
                    pendingLoadNotice = nil
                case .success:
                    pendingLoadNotice = nil
                }
            }
            beginCalibration()
        }
        let mailbox = LatestValueMailbox<CameraDelivery>()
        camera.onSample = { [weak self] observation, alternate, frameStart in
            let delivery = CameraDelivery(observation: observation, alternate: alternate, captureTime: frameStart,
                                          deliveredAt: ProcessInfo.processInfo.systemUptime)
            guard mailbox.offer(delivery) else { return }
            Task { @MainActor in
                guard let entry = mailbox.take(), let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if entry.replaced > 0 {
                    DiagnosticLog.shared.detail(.tracking, "coalesced_frames", [
                        "count": entry.replaced,
                        "main_queue_ms": (max(0, now - entry.value.deliveredAt) * 1000).rounded()
                    ])
                }
                if let capture = entry.value.captureTime, !self.frameFence.accepts(captureTime: capture) {
                    self.staleGenerationFrames += 1
                    if self.staleGenerationFrames == 1 || self.staleGenerationFrames % 30 == 0 {
                        DiagnosticLog.shared.detail(.tracking, "stale_generation_frame", [
                            "count": self.staleGenerationFrames, "generation": self.frameFence.generation])
                    }
                    return
                }
                self.receive(entry.value.observation, frameStart: entry.value.captureTime, now: now, alternate: entry.value.alternate)
            }
        }
        camera.onNeedsManualRetry = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.page = "system"
                self.showRetryTile = true
                self.status = "Webcam non recuperabile da sola. Fissa Riprova webcam."
            }
        }
        camera.onStatus = { [weak self] message in
            Task { @MainActor in
                self?.status = message
                self?.stats.log("camera_status", ["message": message])
            }
        }
        DiagnosticLog.shared.info(.session, "started", [
            "demo": demo, "tracker": camera.usesExperimentalIris ? "mediapipe" : "vision",
            "snap": snapEnabled, "snap_pull": snapPull, "sentence_assist": sentenceAssistEnabled,
            "layout": String(describing: layout), "readiness": String(describing: readiness)
        ])
        stats.log("session_start", ["demo": demo])
        camera.start()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if self.desktopActive { self.desktop.check(now: now); return }
                if now - self.lastSample > 0.3 { self.handleTrackingGap(now: now) }
                // A paused calibration must not be ended by a timer. The receive path already
                // returns early on pause "so nothing completes while the user is not looking",
                // but this deadline lives on a Timer and fired through the pause, ending the
                // calibration during a break.
                if !self.calibrationPaused { self.checkCompactVerificationDeadline(now: now) }
                self.offerDriftAnchorIfDue(now: now)
                self.refreshDiagnostics(now: now)
            }
        }
    }

    private struct BoardGeometry: Equatable {
        let content: CGRect
        let screen: CGRect?
        let scale: CGFloat
    }
    private var boardGeometry: BoardGeometry?

    func handleWindowGeometryChange(window: NSWindow? = nil) {
        if let window {
            let current = BoardGeometry(content: window.contentRect(forFrameRect: window.frame),
                                        screen: window.screen?.frame, scale: window.backingScaleFactor)
            let previous = boardGeometry
            boardGeometry = current
            guard let previous, previous != current else { return }
            if desktopActive { stopDesktop(reason: "Geometria della finestra cambiata.") }
        }
        guard started, !demo else { return }
        if driftAnchor != nil {
            // Moving a window during a quick check invalidates those anchors, not the
            // entire fitted profile. Never switch silently to a full calibration.
            driftTimeout?.cancel(); driftTimeout = nil
            driftAnchor = nil; driftAttempts = 0; recheckingSavedCalibration = false
            endCalibrationActivity(savedMappingAvailable: true)
            resetTracking()
            page = "calibration"
            status = "Finestra spostata durante la verifica. Ripeti Verifica rapida."
            return
        }
        if !calibrating {
            guard isReady else { return }
            if guidedActive { cancelGuidedTest() }
            if motionActive { cancelMotionCheck() }
            setMappingState(.unverified)
            advanceFrameFence()
            resetTracking()
            page = "calibration"
            status = "Geometria della finestra cambiata. Verifica rapida prima di scrivere."
            DiagnosticLog.shared.info(.calibration, "geometry_invalidated", [:])
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        // The machine decides whether a restart is legal, so the rule lives in one place and is
        // covered by its own checks instead of by a guard copied into this function.
        let hasSamples = stageStart != nil || !rows.isEmpty || !firstAnchorSamples.isEmpty
        if calibrating {
            guard machine.shouldRestartForGeometry(samplesCollected: hasSamples,
                                                   sinceLastRestart: now - lastCalibrationRestart) else {
                return
            }
            lastCalibrationRestart = now
            DiagnosticLog.shared.info(.calibration, "restart_geometry", [
                "rows": rows.count, "activity": machine.activity.label
            ])
            // Close the flow *before* starting it again: `beginCalibration` refuses while a
            // calibration owns the camera, which is what stopped the four-restarts-in-700-ms
            // loop. Without this the restart was silently refused and the calibration kept
            // collecting samples tied to the old window geometry — caught by the composition
            // check, not by a session.
            endCalibrationActivity(savedMappingAvailable: false)
            // Restart only because a calibration was already running. The call that follows used
            // to sit *outside* this block, so merely dragging the window started a full eighty
            // seconds of calibration and discarded the mapping — with the user's text still on
            // screen, mid-sentence. A geometry change can only invalidate a calibration; it can
            // never ask for one.
            beginCalibration()
        }
    }

    func setForeground(_ active: Bool) {
        guard active != foreground else { return }
        DiagnosticLog.shared.info(.session, "foreground", ["active": active, "paused": isPaused])
        foreground = active
        if desktopActive { machine.setForeground(active); return }
        if !active && guidedActive { cancelGuidedTest() }
        resetShadowDecoder()
        // The machine keeps its own copy for `allowsSelection` and `consumesFrames`. It was never
        // updated, so those two always believed the app was frontmost: wiring selection to the
        // machine would have fired keys while the user was in another app.
        machine.setForeground(active)
        resetTracking()
        // Coming back to the app must not leave a dead "Riprendi" tile behind: the gaze
        // cannot reach it while the app is not frontmost, so returning is the resume.
        if active, isPaused, !calibrating {
            isPaused = false
            status = "Ripreso. Guarda nella zona neutra per riarmare la tastiera."
            stats.log("pause_auto_resumed", ["trigger": "foreground"])
        }
    }

    func togglePauseShortcut() {
        if desktopActive { stopDesktop(reason: "Pausa manuale."); return }
        if guidedActive { cancelGuidedTest(); return }
        // During calibration there is no keyboard to pause: the shortcut aborts the
        // calibration instead. Without this an unstable camera traps the user in a loop
        // that only a mouse could escape.
        if calibrating {
            abortCalibration()
            return
        }
        isPaused.toggle()
        dwell.reset()
        isDwellLocked = dwell.locked
        filter.reset()
        magnet.reset()
        // Resuming must behave like a fresh start on the pause page: no stale anchor may
        // block the Riprendi tile.
        clearSelectionAnchor()
        progress = 0
        hover = nil
        status = isPaused
            ? "Pausa attiva (Ctrl + < per riprendere o fissa Riprendi)."
            : "Ripreso. Fissa un riquadro; per la prossima scelta basta spostare lo sguardo."
        stats.log("pause_toggled", ["paused": isPaused, "trigger": "shortcut"])
    }

    func checkPermissions() {
        let cam = AVCaptureDevice.authorizationStatus(for: .video)
        let ax = AXIsProcessTrusted()
        if !ax {
            // AXIsProcessTrustedWithOptions only works reliably for notarized apps. For a
            // local development build macOS silently ignores it, so also offer the pane and
            // say exactly what to do: add the app with "+" (not a switch) and then relaunch.
            requestAccessibilityOnce()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
        let camText = cam == .authorized ? "Fotocamera: OK" : "Fotocamera: richiesta/non autorizzata"
        let axText = ax
            ? "Accessibilità: OK"
            : "Accessibilità: NON concessa · in Impostazioni premi + e scegli \(Bundle.main.bundleURL.lastPathComponent), poi riapri Sguardo"
        status = "\(camText) · \(axText)"
        stats.log("permissions_checked", ["camera_authorized": cam == .authorized, "accessibility": ax,
                                         "bundle_path": Bundle.main.bundleURL.path])
    }

    /// Asks macOS for the Accessibility permission, at most once per install.
    ///
    /// The user reported that the app never asked. It did not: the request only ran from
    /// "Controlla permessi" in the menu, so unless someone opened that menu and clicked, the
    /// system prompt was never shown and the app silently could not write into other apps.
    ///
    /// Asked once, on the first launch that is not the demo, and remembered with a key that is
    /// also cleared by "Dimentica tutto" so the diagnostic path is repeatable. A permission
    /// prompt is a system dialog with no "no": it must not reappear on every launch and train
    /// the user to dismiss it without reading.
    private func requestAccessibilityOnce() {
        guard !shadow else { return }
        let key = "sguardo.accessibilityAsked"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        DiagnosticLog.shared.info(.session, "accessibility_prompt", [
            "granted": AXIsProcessTrusted(),
            "bundle": Bundle.main.bundleURL.path
        ])
    }

    /// True when Sguardo may write into other apps. Re-evaluated on every check because
    /// macOS applies a newly granted Accessibility permission to running apps without one.
    var hasAccessibility: Bool { AXIsProcessTrusted() }

    func setSnap(enabled: Bool) {
        snapEnabled = enabled
        magnet = MagneticSnap(pull: enabled ? snapPull : 0)
        snappedRegion = nil
        UserDefaults.standard.set(enabled, forKey: SguardoSettings.snapEnabled)
        stats.log("snap_setting", ["enabled": enabled, "pull": enabled ? snapPull : 0.0])
    }

    /// Re-reads every user-facing setting. Called by the Settings window so the gaze UI and
    /// the stored values never disagree.
    func refreshSettings() {
        let defaults = UserDefaults.standard
        SguardoSettings.registerDefaults()
        snapEnabled = defaults.bool(forKey: SguardoSettings.snapEnabled)
        snapPull = min(1, max(0.2, defaults.double(forKey: SguardoSettings.snapPull)))
        magnet = MagneticSnap(pull: snapEnabled ? snapPull : 0)
        sentenceAssistEnabled = defaults.bool(forKey: SguardoSettings.sentenceAssist)
        calibrationUsesWhiteBackground = defaults.bool(forKey: SguardoSettings.whiteCalibration)
        preferences.comfort = defaults.bool(forKey: SguardoSettings.comfort)
        preferences.longerDwell = defaults.bool(forKey: SguardoSettings.longerDwell)
        preferences.preferLargeTargets = defaults.bool(forKey: SguardoSettings.largeTargets)
        showDiagnostics = defaults.bool(forKey: SguardoSettings.showTracking)
        cachedSuggestions = nil
        stats.log("settings_refreshed", [
            "snap": snapEnabled, "snap_pull": snapEnabled ? snapPull : 0.0,
            "sentence_assist": sentenceAssistEnabled, "comfort": preferences.comfort,
            "longer_dwell": preferences.longerDwell, "large_targets": preferences.preferLargeTargets
        ])
    }

    /// Explicit readiness of the gaze mapping.
    ///
    /// The audit found the previous design conflating three different situations. Loading a
    /// saved profile on Escape skipped the two-anchor verification that startup requires, so a
    /// stale mapping (window moved, head moved, different tracker) was silently trusted. One
    /// state, checked before every activation, is harder to get wrong than scattered guards.
    enum Readiness: Equatable {
        /// No usable mapping: selection must not happen at all.
        case needsCalibration
        /// A profile exists but has not been re-verified in this session and geometry.
        case verifyingSaved
        /// Verified and geometry unchanged: the keyboard may select.
        case ready
    }

    /// True only when a mapping exists and has been verified for the current geometry.
    /// Read by `receive` before any activation.
    var isReady: Bool { machine.mapping.allowsSelection }

    /// The machine's view of the mapping, kept as one read so `readiness` cannot be the one
    /// that is consulted by mistake.
    var mapping: MappingState { machine.mapping }

    /// Leaves calibration and returns to a usable keyboard. A saved profile is only *offered*
    /// for verification, never adopted silently: selecting on an unverified mapping is
    /// guesswork and it is exactly the state the audit called out.
    /// Leaves whatever flow is running.
    ///
    /// One escape hatch for every flow, because Escape used to mean "abort a calibration" only:
    /// during a guided test or the motion check it did nothing at all, and those flows draw no
    /// keyboard, so the only exit was a tile that was not on screen. The user was trapped.
    func abortCurrentFlow() {
        if desktopActive { stopDesktop(reason: "Arresto manuale."); return }
        switch machine.activity {
        case .idle:
            if calibrationFailure != nil { dismissCalibrationFailure() }
            return
        case .calibrating:
            abortCalibration()
        case .guidedTest:
            cancelGuidedTest()
        case .motionCheck:
            cancelMotionCheck()
        }
    }

    func dismissCalibrationFailure() {
        calibrationFailure = nil
        calibrationFailureRates = []
        page = "calibration"
        status = "Calibrazione non utilizzabile. Ricalibra quando vuoi."
    }

    func abortCalibration() {
        calibrationRetry?.cancel()
        calibrationRetry = nil
        driftTimeout?.cancel()
        driftTimeout = nil
        driftAnchor = nil
        driftAttempts = 0
        compactVerificationDeadline = nil
        recheckingSavedCalibration = false
        resetTracking()
        // Leaving a calibration always states what the mapping is worth afterwards, from one
        // place. Reading the disk here and setting `readiness` separately is how an aborted
        // calibration could leave selection enabled on a stale profile.
        let saved = activeCalibrationProfile.flatMap { CalibrationStore.load($0, expectedFingerprint: camera.profileFingerprint) }
        endCalibrationActivity(savedMappingAvailable: saved != nil)
        if let saved {
            calibration = saved.calibration
            baseline = saved.baseline
            layout = saved.layout
            precision = saved.precision
            residualField = saved.residualField
            pursuitGainFactor = saved.pursuitGainFactor ?? 1
            trainingRMSE = saved.trainingRMSE
            page = "calibration"
            // Offer the check, do not assume it passed. The drift check is the same test startup
            // uses, so an aborted calibration ends in a verifiable state.
            status = "Calibrazione annullata. C'è una calibrazione salvata del \(Self.calibrationDateFormatter.string(from: saved.savedAt)): verificala con Verifica rapida."
        } else {
            layout = .unavailable
            page = "calibration"
            status = "Calibrazione annullata e nessuna calibrazione salvata. Fissa Ricalibra quando puoi."
        }
        stats.log("calibration_aborted", ["offeredSaved": activeCalibrationProfile != nil])
    }

    private static let calibrationDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.locale = Locale(identifier: "it_IT")
        return f
    }()

    /// Records a selection and returns the dwell duration to use, after the fatigue defence.
    /// It never shortens the decision layer's duration: it only makes a tiring session easier.
    private func sessionQualityAdvice(duration: Double, now: Double) -> Double {
        qualityTracker.observe(tremor: tremor)
        if filter.isStationary, tremor > 0, tremor < 0.05 {
            personal.observeTremor(calm: tremor)
        }
        let snapshot = qualityTracker.update(framesPerSecond: 30)
        if snapshot.recommendation != sessionQuality.recommendation {
            stats.log("session_quality", [
                "recommendation": String(describing: snapshot.recommendation),
                "tremor": round(snapshot.tremor * 10000) / 10000,
                "miss_rate": round(snapshot.missRate * 1000) / 1000,
                "samples": snapshot.samples
            ])
            if snapshot.recommendation == .verifyDrift, !calibrating, driftAnchor == nil {
                status = "Segnale affaticato: propongo la verifica a due punti da Sistema → Calibrazione."
            }
        }
        sessionQuality = snapshot
        return qualityTracker.adjustedDwell(duration, snapshot: snapshot)
    }

    /// An undo means the previous selection was wrong. Counting it is what turns "miss
    /// rate" into a measurement instead of a guess.
    func noteCorrection() {
        qualityTracker.recordCorrection()
        // The user rejected the last selection, so the samples gathered recently describe a
        // state that produced an error. They are dropped, not used as a negative correction.
        online.recordRejected(time: ProcessInfo.processInfo.systemUptime)
        stats.log("selection_corrected", ["tremor": round(tremor * 10000) / 10000])
    }

    /// Records a confirmed selection for the online calibration, and commits an update when
    /// enough observations agree.
    private func recordOnlineObservation(tile: Int, features: [Double], predicted: Point,
                                         uncertainty: Double, time: Double) {
        guard onlineCalibrationEnabled, isReady, !calibrating else { return }
        guard tiles.indices.contains(tile) else { return }
        let region = regions.indices.contains(tile) ? regions[tile] : nil
        guard let region else { return }
        let centre = Point(region.x + region.w / 2, region.y + region.h / 2)
        online.recordConfirmed(features: features, predicted: predicted, target: centre,
                               uncertainty: uncertainty, time: time)
        guard online.canAttemptUpdate else { return }

        let before = anchorError(withOffset: Point(0, 0))
        let committed = online.commitIfSupported(
            anchorErrorBefore: before,
            anchorErrorAfter: { candidate in self.anchorError(withOffset: candidate) })
        if committed {
            status = "Mappatura corretta dalle tue conferme: \(online.summary)"
            DiagnosticLog.shared.info(.calibration, "online_calibration_committed",
                                      ["offset_x": online.offset.x, "offset_y": online.offset.y,
                                       "samples": online.sampleCount])
        }
    }

    /// How noisy a drift fixation is allowed to be before it is refused.
    ///
    /// Derived from this calibration's own error instead of a constant. A fixation cannot be
    /// quieter than the instrument, and the previous fixed 0.030 gate was below this user's
    /// measured 6.7%: it refused every anchor, on every launch, forever.
    var driftSpreadLimit: Double {
        let measured = calibration.error.isFinite ? calibration.error : 0.030
        return min(0.120, max(0.030, measured * 1.2))
    }

    /// Fit error on the original calibration points after adding `offset` to the mapping.
    private func anchorError(withOffset offset: Point) -> Double {
        guard !anchorPoints.isEmpty else { return calibration.error }
        let total = anchorPoints.reduce(0.0) { sum, anchor in
            guard let predicted = calibration.predict(anchor.features) else { return sum + 1 }
            let corrected = Point(predicted.x + offset.x, predicted.y + offset.y)
            return sum + pow(corrected.distance(anchor.target), 2)
        }
        return sqrt(total / Double(anchorPoints.count))
    }

    /// Adjusts how firmly the magnet holds a key, *in memory only*.
    ///
    /// A repair must be reversible, and persistence made it irreversible: the previous version
    /// wrote the new value to UserDefaults, so the rollback's `refreshSettings` reloaded the
    /// value the repair had just written. Nothing was restored, and the change survived a
    /// relaunch. The ladder now snapshots the user's value, applies the change in memory, and
    /// either commits it explicitly when the measurements improve or drops it.
    func setSnapPullInMemory(_ pull: Double) {
        snapPull = min(1, max(0.2, pull))
        magnet = MagneticSnap(pull: snapEnabled ? snapPull : 0)
    }

    /// Commits the current in-memory snap value as the user's preference.
    func commitSnapPull() {
        UserDefaults.standard.set(snapPull, forKey: SguardoSettings.snapPull)
    }

    /// Snapshot of the settings a repair may touch, so it can be restored exactly.
    struct RepairSnapshot {
        let snapPull: Double
        let snapEnabled: Bool
        let preferLargeTargets: Bool
        let comfort: Bool
    }

    func takeRepairSnapshot() -> RepairSnapshot {
        RepairSnapshot(snapPull: UserDefaults.standard.object(forKey: SguardoSettings.snapPull) != nil
                        ? UserDefaults.standard.double(forKey: SguardoSettings.snapPull) : AdaptiveFilter.defaultCutoff,
                       snapEnabled: snapEnabled,
                       preferLargeTargets: preferences.preferLargeTargets,
                       comfort: preferences.comfort)
    }

    /// Restores exactly what the snapshot captured, both in memory and on disk.
    func restore(_ snapshot: RepairSnapshot) {
        // UserDefaults is authoritative: a temporary repair must not overwrite edits made
        // in Settings while the repair was being measured.
        refreshSettings()
        DiagnosticLog.shared.info(.repair, "restored",
                                  ["snap_pull": snapPull, "snap": snapEnabled,
                                   "large": preferences.preferLargeTargets,
                                   "comfort": preferences.comfort])
    }

    /// True while the magnet holds this key, even if the dwell has not started yet.
    func isSnapped(_ index: Int) -> Bool { snappedRegion == index }

    /// Convenience for views that work with a tile id rather than its index.
    func isSnapped(indexFor tileID: String) -> Bool {
        snappedRegion.map { String($0) == tileID } ?? false
    }

    /// Called from the Settings window; keeps confirmation explicit.
    func clearSavedCalibration() {
        if let profile = activeCalibrationProfile { CalibrationStore.clear(profile) }
        beginCalibration()
    }

    /// Guards against a calibration being restarted by the very geometry change it caused.
    ///
    /// The log shows four `begin` events in 700 ms. The chain: `beginCalibration` shows the white
    /// panel, the panel change resizes the board, `didResize` calls this method, and the guard
    /// "nothing collected yet, so moving is harmless" let it through — because a calibration
    /// that has just started has collected nothing. Each restart caused another resize. The
    /// single guard below is the one that was missing: a restart is only honoured when there is
    /// really something to discard.
    private func handleTrackingGap(now: Double) {
        if driftAnchor != nil { driftRejections["no_frame", default: 0] += 1 }
        if now - lastSample > 0.3 {
            DiagnosticLog.shared.detail(.tracking, "tracking_gap",
                                         ["gap_s": ((now - lastSample) * 100).rounded() / 100,
                                          "page": page, "calibrating": calibrating])
        }
        resetTracking(preserveFixation: calibrating && now - lastSample <= 0.45)
    }

    func resetTracking(preserveFixation: Bool = false) {
        gaze = nil
        hover = nil
        progress = 0
        dwell.reset()
        isDwellLocked = dwell.locked
        filter.reset()
        magnet.reset()
        snappedRegion = nil
        tremor = 0
        clearSelectionAnchor()
        recent.removeAll(keepingCapacity: true)
        rawRecent.removeAll(keepingCapacity: true)
        peakDwellProgress = 0
        lastHoveredTile = nil
        lastEvidence.removeAll(keepingCapacity: true)
        guard !preserveFixation else { return }
        stageStart = nil
        elapsed = 0
        calibrationProgress = 0
        collected.removeAll(keepingCapacity: true)
        pairedCollected.removeAll(keepingCapacity: true)
        driftSamples.removeAll(keepingCapacity: true)
    }

    var diagnosticConfiguration: [String: Any] {
        let compact = preferences.permitsCompactLayout(quality: layout)
        return [
            "tracker": camera.usesExperimentalIris ? "mediapipe" : "vision",
            "filter_cutoff_hz": filterCutoff,
            "snap_pull": snapEnabled ? snapPull : 0.0,
            "layout": calibrating ? "calibration" : (compact ? "compact" : "spacious"),
            "longer_dwell": preferences.longerDwell,
            "prefer_large_targets": preferences.preferLargeTargets,
            "calibration_version": SavedCalibration.currentAlgorithmVersion
        ]
    }

    private func refreshDiagnostics(now: Double) {
        if let value = diagnostics.snapshot(now: now) {
            if now >= nextStatsLog {
                nextStatsLog = now + 2.0
                let rawJ = jitterOf(rawRecent)
                let filtJ = jitterOf(recent)
                let measurements: [String: Any] = [
                    "fps": round(value.framesPerSecond * 10) / 10,
                    "usable_pct": round(value.usableFraction * 1000) / 10,
                    "median_delay_ms": round(value.medianDelayMilliseconds * 10) / 10,
                    "p95_delay_ms": round(value.p95DelayMilliseconds * 10) / 10,
                    "rejected_pose": value.rejectedPose,
                    "late": value.late,
                    "raw_jitter": round(rawJ * 10000) / 10000,
                    "filtered_jitter": round(filtJ * 10000) / 10000,
                    "sigma": round(sigma * 10000) / 10000,
                    "tremor": round(tremor * 10000) / 10000,
                    "snapped_region": snappedRegion.map(String.init) ?? "none",
                    "stationary": filter.isStationary,
                    "gaze_x": round((gaze?.x ?? -1) * 1000) / 1000,
                    "gaze_y": round((gaze?.y ?? -1) * 1000) / 1000,
                    "dwell_locked": isDwellLocked,
                    "calibrating": calibrating,
                    "page": page
                ]
                stats.log("tracking_summary", measurements.merging(diagnosticConfiguration) { current, _ in current })
            }
            if showDiagnostics && now >= nextDiagnosticsRefresh {
                nextDiagnosticsRefresh = now + 0.7
                diagnosticsLabel = String(
                    format: "%.0f FPS · validi %.0f%% · ritardo %.0f / %.0f ms (mediana / p95) · fuori posa %d · in ritardo %d",
                    value.framesPerSecond, value.usableFraction * 100, value.medianDelayMilliseconds,
                    value.p95DelayMilliseconds, value.rejectedPose, value.late
                )
            }
        } else if showDiagnostics && now >= nextDiagnosticsRefresh {
            nextDiagnosticsRefresh = now + 0.7
            diagnosticsLabel = "In attesa di fotogrammi…"
        }
    }

    private func jitterOf(_ pts: [Point]) -> Double {
        guard !pts.isEmpty else { return 0 }
        let c = Double(pts.count)
        let m = Point(pts.map(\.x).reduce(0, +) / c, pts.map(\.y).reduce(0, +) / c)
        return sqrt(pts.reduce(0) { $0 + pow($1.distance(m), 2) } / c)
    }

    /// Saves the personal model at most once a minute. Writing at frame rate would be a disk
    /// problem for a file that changes slowly, and every write is a chance to corrupt it.
    func persistPersonalIfNeeded(now: Double) {
        guard !shadow, !demo, now - lastPersonalSave > 60 else { return }
        lastPersonalSave = now
        personal.updatedAt = Date()
        PersonalStore.save(personal)
    }

    /// The promise the roadmap makes, as one button: everything learned about this person goes.
    func forgetPersonal() {
        PersonalStore.forget()
        personal = PersonalModel()
        // Forget the "already asked" flag too, so the permission prompt can be reproduced when
        // someone is diagnosing why insertion into another app does not work.
        UserDefaults.standard.removeObject(forKey: "sguardo.accessibilityAsked")
        stats.log("personal_forgotten", [:])
        status = "Ho dimenticato tutto ciò che avevo imparato su di te."
    }

    func receive(_ o: Observation?, frameStart: Double? = nil,
                 now: Double = ProcessInfo.processInfo.systemUptime, alternate: Observation? = nil) {
        if desktopActive { receiveDesktop(o,now:now); return }
        guard foreground, calibrationFailure == nil else { resetShadowDecoder(); return }
        // A paused calibration consumes nothing: no sample, no deadline, no repair, no timer.
        // Checked before anything else on purpose. A break is a break — the camera and the
        // window stay live, and that is all. Leaving the watchdog or the compact-verification
        // deadline running would end the calibration while the user had their eyes closed.
        if calibrationPaused {
            if let o { _ = driftFilter.update(Point(0.5, 0.5), time: o.time) }
            return
        }
        feedHealth(o, processingDelay: frameStart.map { now - $0 } ?? 0, now: now)
        evaluateRepairOutcome(now: now)
        persistPersonalIfNeeded(now: now)
        checkCompactVerificationDeadline(now: now)
        var result: TrackingDiagnostics.Result = .missingLandmarks
        defer {
            if let frameStart, frameStart <= now {
                diagnostics.record(time: frameStart, processingDelay: now - frameStart, result: result)
                // Every rejected frame now has a reason in the log. Before, the app simply
                // stopped tracking and nothing recorded which guard had fired.
                if result != .accepted, now - lastRejectedLog > 1.0 {
                    lastRejectedLog = now
                    DiagnosticLog.shared.detail(.tracking, "frame_\(result)",
                        ["delay_ms": ((now - frameStart) * 1000).rounded(),
                         "age_ms": o.map { ((now - $0.time) * 1000).rounded() } ?? -1,
                         "quality": o?.quality ?? -1,
                         "page": page, "calibrating": calibrating])
                }
            }
        }
        if let frameStart, now - frameStart >= 0.25 { result = .late }
        guard let o, o.quality >= 0.55, (0..<0.25).contains(now - o.time),
              !o.features.isEmpty, o.features.allSatisfy(\.isFinite) else {
            if guidedActive { collectScience(nil, time: frameStart ?? now); return }
            if compareDecoders && isReady && !calibrating { shadowMissing += 1; streamingDecoder.noteMissing(time: frameStart ?? now); fusedDecoder.noteMissing(time: frameStart ?? now); scienceDecoder.noteMissing(time: frameStart ?? now) }
            handleTrackingGap(now: now)
            return
        }
        if calibrating && now - lastSample > 0.45 { resetTracking() }
        lastSample = now
        // Exactly one destination per sample. The motion check sets `calibrating` so the
        // keyboard stays out of the way, which meant this branch swallowed its samples and
        // `collectMotion` was never reached: the check started and then produced nothing.
        // A5/A2 of the audit, reproduced in the Model.
        if guidedActive {
            guard isReady, baseline.count == FeatureLayout.count, o.features.count == FeatureLayout.count,
                  FeatureLayout.poseIsMeasured(in: o.features, poseAvailable: o.poseAvailable) == calibration.poseMeasured,
                  FeatureLayout.poseIndices.allSatisfy({ abs(baseline[$0]-o.features[$0]) < 0.14 }),
                  let raw = calibration.predict(o.features) else {
                result = .rejectedPose; collectScience(nil, time: o.time); return
            }
            result = .accepted
            let mapped = CalibrationMapping.correct(online.correct(raw), gain: pursuitGainFactor, field: residualField)
            collectScience(driftTransform.apply(mapped), time: o.time)
            return
        }
        if motionActive {
            result = .accepted
            if let raw = calibration.predict(o.features) { collectMotion(raw, time: o.time) }
            return
        }
        if pursuitActive {
            guard FeatureLayout.poseIsMeasured(in: o.features, poseAvailable: o.poseAvailable) == calibration.poseMeasured else {
                result = .rejectedPose
                poseRefusedFrames += 1
                return
            }
            result = .accepted
            // Raw prediction: the pursuit measures the mapping, so it must not be given a
            // mapping already corrected by the quantity it is measuring.
            if let raw = calibration.predict(o.features) { collectPursuit(raw, time: o.time) }
            return
        }
        if calibrating && driftAnchor == nil {
            if let mode = collectionPoseMode, mode != FeatureLayout.poseIsMeasured(in: o.features, poseAvailable: o.poseAvailable) {
                result = .rejectedPose
                poseRefusedFrames += 1
                return
            }
            result = .accepted
            // A pending retry means the calibration is about to be restarted; collecting into
            // it is pointless. The first version *silently* discarded every sample, so the grid
            // sat at point 1 with a live-looking progress bar — the user could not tell that
            // nothing was being recorded.
            if calibrationRetry == nil {
                collect(o, alternate: alternate)
            } else if collected.isEmpty, stageStart == nil, now - lastRetryNotice > 3 {
                lastRetryNotice = now
                status = "Pausa prima di ripartire: la calibrazione ricomincia tra poco."
            }
            return
        }
        guard let predicted = calibration.predict(o.features) else { return }
        // The online correction is a translation learned from the user's confirmed selections.
        let raw = online.correct(predicted)
        // Compare exactly the pose columns, by index. `suffix(6)` started including the eyelid
        // when that feature was appended, so a face that merely looked down was rejected as
        // "head moved": the guard has to name the columns it means.
        let pose = FeatureLayout.poseIndices
        // The length check and the comparisons must not be in the same condition. They were,
        // and the else-branch then indexed `baseline[a]` with the same indices the guard had just
        // rejected: as soon as the counts disagreed, the "report why" branch crashed with
        // `Index out of range` instead of reporting anything. Reproduced from the crash report
        // (Model.swift:929, SIGTRAP, EXC_BREAKPOINT) — the app died the moment a frame arrived
        // whose feature count differed from the baseline, which is exactly what happens after a
        // calibration is restarted or aborted mid-session.
        guard baseline.count == o.features.count, o.features.count >= FeatureLayout.count else {
            result = .rejectedPose
            // Say the shape mismatch instead of guessing at a pose difference that cannot be
            // computed. This is a real state (a stale baseline), not noise, and it must be
            // visible: it means calibration has not completed for this session.
            DiagnosticLog.shared.warning(.tracking, "feature_shape_mismatch", [
                "baseline": baseline.count, "features": o.features.count,
                "expected": FeatureLayout.count, "calibrating": calibrating,
                "readiness": String(describing: readiness)
            ])
            status = "Il modello non corrisponde al segnale: ricalibra (o annulla con Esc)."
            resetTracking()
            return
        }
        // A pose the extractor did not measure is not a pose of zero: compare like with like.
        // A model fitted on measured pose cannot be applied to placeholder columns, and a
        // model fitted on placeholders (every profile saved before the pose was measured)
        // must not suddenly see the three columns move. Either way the frame is refused with
        // a reason, instead of passing a guard that compares a number to its own placeholder.
        let framePoseMeasured = FeatureLayout.poseIsMeasured(in: o.features, poseAvailable: o.poseAvailable)
        guard framePoseMeasured == calibration.poseMeasured else {
            result = .rejectedPose
            resetShadowDecoder()
            poseRefusedFrames += 1
            stats.log("pose_unmeasured", ["frame": framePoseMeasured, "model": calibration.poseMeasured])
            return
        }
        guard pose.allSatisfy({ abs(baseline[$0] - o.features[$0]) < 0.14 }) else {
            result = .rejectedPose
            let diffs: [Double] = pose.map { (a: Int) in
                (abs(baseline[a] - o.features[a]) * 1000).rounded() / 1000
            }
            stats.log("pose_rejected", ["diffs_yaw_pitch_roll_x_y_w": diffs, "page": page])
            status = "Posa fuori dalla calibrazione: torna alla posizione iniziale o ricalibra."
            resetShadowDecoder()
            resetTracking()
            return
        }
        result = .accepted
        // Order matters, and it is the order of the two causes:
        //  1. the residual field corrects a *fixed* error of the linear mapping (lens, screen
        //     perspective, off-axis eye) — it is a property of the geometry, so it applies to
        //     the mapped point directly;
        //  2. the drift transform corrects a *change* of that geometry (head moved, posture
        //     shifted) — it acts on the corrected point.
        // Applying them the other way round would let a scale correction change which part of
        // the field is sampled, which is not what a head movement does.
        // The measured gain of the moving phase, applied to every prediction. It corrects a
        // mapping that under- or over-shoots, which no static point can reveal.
        let mapped = CalibrationMapping.correct(raw, gain: pursuitGainFactor, field: residualField)
        if let anchor = driftAnchor {
            driftFramesSeen += 1
            // The anchor measures where the mapping — including the field — puts the gaze.
            // Measuring the raw prediction here and correcting the field-corrected one would
            // attribute the field's own offset to drift and remove the field's benefit.
            //
            // Smoothed, not raw: the whole point of the filter is that one frame is mostly
            // noise. The transform in force is deliberately *not* applied — a drift measurement
            // is absolute, so the correction that comes out of it replaces the old one rather
            // than composing with it.
            collectDrift(driftFilter.update(mapped, time: o.time), time: o.time, anchor: anchor)
            return
        }
        let p = driftTransform.apply(mapped)
        if now - lastValid > 0.5 {
            filter.reset(); magnet.reset(); recent = []; rawRecent = []
        }
        lastValid = now
        rawRecent.append(p)
        if rawRecent.count > 20 { rawRecent.removeFirst() }

        let regionList = regions
        let smoothed = filter.update(p, time: o.time)
        // Magnetic snap with hysteresis. The magnet keeps one region until the raw gaze
        // leaves its release radius, so boundary noise cannot hop between adjacent keys.
        let snapped = magnet.update(smoothed, regions: regionList)
        let g = snapped.point
        snappedRegion = snapped.region

        let filteredInside = (0...1).contains(g.x) && (0...1).contains(g.y)
        gaze = filteredInside ? g : nil
        tremor = filter.isStationary ? filter.residualSpread : 0
        recent.append(g)
        if recent.count > 20 { recent.removeFirst() }

        // Uncertainty reflects the tremor the user actually sees: the measured stationary
        // spread when settled, the recent window spread while moving.
        let jitter = filter.isStationary ? max(0.006, filter.residualSpread) : jitterOf(recent)
        sigma = CalibrationQuality.uncertainty(error: calibration.error, jitter: jitter)
        lastJitter = jitter

        // Two independent readings of the same gaze, deliberately not derived from each other:
        //  - `evidence` is computed on the filtered point *before* the magnet, so it is the
        //    only clean judge of which key the eyes are on;
        //  - the magnet decides what to *show* and which key to hold.
        // Computing both from the snapped point was self-referential: the magnet pulled the
        // gaze into a key and that same pulled point then "confirmed" the key. An audit
        // reproduced it numerically (raw chose region 1 with margin 0.46; recomputed on the
        // snapped point, region 0 with margin 0.99).
        let evidence = CalibrationQuality.selectionEvidence(smoothed, regions: regionList, sigma: sigma)
        let (masses, best, margin, _) = evidence
        // The snapped region wins over a neighbour that happens to carry slightly more
        // probability at the shared border, so the highlight never flickers across keys.
        let candidate = snapped.region ?? best
        let candidateMass = masses.indices.contains(candidate) ? masses[candidate] : 0
        let rawInside = (0...1).contains(p.x) && (0...1).contains(p.y)
        // Agreement is measured against the snapped region's own envelope: a snap to the
        // centre of a large key legitimately pulls far from a raw gaze sitting at its edge.
        let agrees: Bool
        if let index = snapped.region, regionList.indices.contains(index) {
            let region = regionList[index]
            let centre = Point(region.x + region.w / 2, region.y + region.h / 2)
            agrees = p.distance(centre) <= MagneticSnap.releaseRadius(for: region)
        } else {
            agrees = p.distance(g) < 0.13
        }
        // Neutral is a property of the raw gaze only. The magnet deliberately keeps `g`
        // clamped inside the key it holds — its release radius reaches into the neutral
        // strip — so asking `isNeutral(g)` made a gaze parked in the strip still count as
        // "on the key" and unlocked the same tile again.
        let neutral = CalibrationQuality.isNeutral(p)
        // The tile that occupies the point of the last selection stays blocked until the
        // gaze leaves its box. The box is looked up in the *current* layout, so after a page
        // change the new tile under the gaze cannot fire by itself, while a neighbouring key
        // is immediately available without any trip to the top strip. Repeating a key is
        // still possible: leave its box and come back.
        // Where the gaze actually was when the last tile fired. This one condition decides
        // both questions: "is the user still parked on what they just used?" and "did the
        // page change under their eyes?". A tile that disappears is NOT a release — treating
        // it as one made the new tile under the same gaze fire immediately.
        let parked = lastSelectionPoint.map { p.distance($0) < max(0.055, filter.residualSpread * 3) } ?? false
        // Re-arming costs a small nudge (or the neutral strip). It does not cost a trip to
        // the top: that is the fatigue fix. And it is never purely time-based, because a
        // page change leaves the eyes in place.
        let released = neutral || !parked
        let tileID = String(candidate)
        // A gaze still travelling must never accumulate dwell: otherwise a fast move can
        // fire on a key it merely crosses on the way (the classic Midas-touch failure).
        let settled = !filter.isStationary ? filter.currentSpeed < 0.45 : true
        // The snapped key must also agree with the probability map. Geometry alone can hold
        // the wrong key for a frame while the gaze travels between pages; probability alone
        // can favour a neighbour across a border. Requiring both is what stops the
        // wrong-key activation.
        let geometryAgrees = candidate == best || candidateMass >= masses[best] * 0.75
        let enabled = tiles.contains { $0.id == tileID && $0.isEnabled }
        // Highlight follows the snapped key even while the eyes travel: the user needs to see
        // where the magnet is. Activation is stricter and only countenanced once settled.
        // The tile that fired last is blocked only while the gaze is still parked on the
        // exact spot where it fired. Leaving that spot re-arms it, so a repeat is a nudge.
        // Two things must not fire while the eyes are parked: the key that just fired (a
        // repeat needs a deliberate move) and whatever key replaces it after a page change
        // (otherwise a single fixation selects twice). A nudge re-arms everything, and the
        // block never outlives the pause it protects because `parked` is pure geometry.
        let resendBlocked = parked
        let highlighted = rawInside && agrees && geometryAgrees && enabled && !resendBlocked
        // A repair page must be usable while the mapping is broken: that is why the user is
        // looking at it. Everywhere else, selection needs a verified mapping.
        let selectionAllowed = isReady || (mapping.allowsSelectionWithoutMapping && isRepairPage)
        let accepted = selectionAllowed && highlighted && settled && candidateMass > 0.38 && margin > 0.10
        hover = highlighted ? tileID : nil
        lastEvidence = masses
        // A blocked tile is not merely "not accepted": any dwell already in progress on it
        // must be cancelled, otherwise the timer started before the block survives it and
        // fires on the release.
        if resendBlocked { dwell.cancelCandidate() }
        let id = neutral ? nil : (accepted ? tileID : "uncertain")
        let wasLocked = dwell.locked
        let decision = systemOne.decide(
            .init(bestMass: masses[best], margin: margin, sigma: sigma, speed: filter.currentSpeed, resuming: isPaused),
            preferences: preferences
        )
        systemOneFast = decision.isFastPath
        let duration = sessionQualityAdvice(duration: decision.dwellDuration, now: o.time)
        dwellDuration = duration
        if compareDecoders {
            observeShadow(time: o.time, raw: p, filtered: smoothed, masses: masses,
                          neutral: neutral, stable: settled, duration: duration, alternate: alternate)
        }
        // While locked, a longer fixation on the tile arms the keyboard, so the eyes never
        // have to travel to the neutral strip. `accepted` already requires the same
        // probability, settling and readiness a normal selection needs, so the longer hold is
        // the only extra cost — and it only applies to a tile the user is really looking at.
        let armingDuration = dwell.locked ? duration * Dwell.armingMultiplier : nil
        if let action = dwell.update(id, time: o.time, duration: duration,
                                     released: released, neutral: neutral,
                                     armingDuration: armingDuration), let tile = Int(action) {
            if compareDecoders && isReady && !isRepairPage && !isPaused { shadowBaseline += 1 }
            lastSelectedTile = tile
            lastSelectionEcho = tiles.indices.contains(tile) ? tiles[tile].title : nil
            selectionToken += 1
            lastSelectionPoint = p
            lastSelectionTime = o.time
            qualityTracker.recordSelection(at: o.time, confirmed: true)
            personal.observeDwell(duration)
            recordOnlineObservation(tile: tile, features: o.features, predicted: p,
                                    uncertainty: regionList.indices.contains(tile)
                                        ? min(regionList[tile].w, regionList[tile].h) / 2 : 0.09,
                                    time: o.time)
            lastSelectionRegion = regionList.indices.contains(tile) ? regionList[tile] : nil
            // A selected tile does not establish where the user meant to look.
            // Only the explicit two-point check may alter the drift offset.
            DiagnosticLog.shared.detail(.decision, "select", [
                "page": page, "tile": tile, "duration_s": (duration * 100).rounded() / 100,
                "sigma": (sigma * 10000).rounded() / 10000,
                "tremor": (tremor * 10000).rounded() / 10000,
                "masses": masses.map { ($0 * 1000).rounded() / 1000 },
                "best": best, "candidate": candidate, "margin": (margin * 1000).rounded() / 1000,
                "raw": [p.x, p.y], "filtered": [smoothed.x, smoothed.y], "snapped": [g.x, g.y],
                "snapped_region": snappedRegion ?? -1,
                "settled": settled, "parked": parked, "ready": isReady
            ])
            stats.log("dwell_select", [
                "page": page, "tile": tile, "duration_s": round(duration * 100) / 100,
                "sigma": round(sigma * 10000) / 10000,
                "tremor": round(tremor * 10000) / 10000,
                "system1_fast": decision.isFastPath,
                "system1_conf": round(decision.confidence * 1000) / 1000
            ])
            peakDwellProgress = 0
            lastHoveredTile = nil
            // The key has been used: the next one must be earned at its own position, not
            // inherited from where the previous key was on the page before.
            magnet.release()
            select(tile)
        } else {
            if wasLocked && !dwell.locked {
                stats.log("dwell_unlocked", ["page": page, "gaze_x": round(g.x * 1000) / 1000, "gaze_y": round(g.y * 1000) / 1000])
            }
            if dwell.progress > peakDwellProgress, let hover {
                peakDwellProgress = dwell.progress
                lastHoveredTile = hover
            } else if dwell.progress == 0, peakDwellProgress > 0.15 {
                DiagnosticLog.shared.detail(.decision, "dwell_aborted", [
                    "page": page, "tile": lastHoveredTile ?? "?",
                    "peak": (peakDwellProgress * 100).rounded() / 100,
                    "reason": id ?? "neutral", "sigma": (sigma * 10000).rounded() / 10000
                ])
                stats.log("dwell_aborted", [
                    "page": page, "tile": lastHoveredTile ?? "?",
                    "peak_progress": round(peakDwellProgress * 100) / 100,
                    "reason": id ?? "neutral", "sigma": round(sigma * 10000) / 10000
                ])
                peakDwellProgress = 0
                lastHoveredTile = nil
            }
        }
        isDwellLocked = dwell.locked
        progress = dwell.progress
    }
    private func resetShadowDecoder() {
        streamingDecoder.invalidate(); scienceDecoder.invalidate(); fusedDecoder.invalidate(); pairedFilter.reset()
        scienceAnchor = nil
        shadowSignature = []
        shadowAnchor = nil; shadowPreviousPoint = nil
    }

    /// Never calls select or modifies the production mapping, dwell or text. Only aggregate
    /// numeric counters are logged; neither tile labels nor key sequences are exported.
    private func observeShadow(time: Double, raw: Point, filtered: Point, masses: [Double],
                               neutral: Bool, stable: Bool, duration: Double, alternate: Observation?) {
        guard isReady, !calibrating, !isPaused, !isRepairPage, !demo else {
            resetShadowDecoder(); return
        }
        let currentTiles = tiles
        guard currentTiles.count == masses.count, masses.count >= 2 else { resetShadowDecoder(); return }
        let signature = [page] + currentTiles.map { $0.id + "|" + $0.title + "|" + String($0.isEnabled) }
        if signature != shadowSignature {
            shadowGeneration &+= 1
            if !shadowSignature.isEmpty { shadowAnchor = shadowPreviousPoint; scienceAnchor = shadowPreviousPoint }
            shadowSignature = signature
        }
        let released = shadowAnchor.map { raw.distance($0) >= max(0.055, filter.residualSpread * 3) } ?? false
        let keyMasses = masses.indices.map { currentTiles[$0].isEnabled ? masses[$0] : 0 }
        let neutralMass = Region("neutral", 0, 0, 1, 0.36).mass(filtered, sigma: sigma)
        let outside = max(0, 1 - keyMasses.reduce(0, +) - neutralMass)
        let inside = (0...1).contains(raw.x) && (0...1).contains(raw.y)
        let scores: [Double]? = stable && inside ? keyMasses + [neutralMass, outside] : nil
        shadowFrames += 1
        if scores == nil { shadowMissing += 1 }
        let chosen = streamingDecoder.update(time: time, layout: shadowGeneration,
                                             keyCount: masses.count, scores: scores,
                                             anchorValid: isReady, released: released && scores != nil,
                                             neutral: neutral, dwell: max(0.58, duration))
        if chosen != nil { shadowCandidates += 1; shadowAnchor = raw }
        let scienceReleased = scienceAnchor.map { raw.distance($0) >= max(0.055, filter.residualSpread * 3) } ?? false
        if !stable && inside {
            scienceDecoder.noteMovement(time: time)
        } else if scienceDecoder.update(time: time, layout: shadowGeneration, keyCount: masses.count,
                                        scores: scores, anchorValid: isReady, released: scienceReleased && scores != nil,
                                        neutral: neutral, dwell: max(0.58, duration)) != nil {
            scienceCandidates += 1; scienceAnchor = raw
        }
        observeFused(time: time, primary: scores, primaryNeutral: neutral, alternate: alternate,
                     duration: duration, tiles: currentTiles)
        if scores != nil { shadowPreviousPoint = raw }
        if shadowLastReport == nil { shadowLastReport = time }
        if let last = shadowLastReport, time - last >= 10 {
            DiagnosticLog.shared.info(.decision, "shadow_decoder_summary", [
                "eligible_frames": shadowFrames, "missing_frames": shadowMissing,
                "shadow_candidates": shadowCandidates, "science_candidates": scienceCandidates, "baseline_activations": shadowBaseline,
                "independent_experts": pairedProfile == nil ? 1 : 2, "fusion_available": pairedProfile != nil,
                "paired_frames": pairedFrames, "fused_frames": fusedFrames, "fusion_candidates": fusedCandidates
            ])
            shadowFrames = 0; shadowMissing = 0; shadowCandidates = 0; scienceCandidates = 0; shadowBaseline = 0
            pairedFrames = 0; fusedFrames = 0; fusedCandidates = 0
            shadowLastReport = time
        }
    }

    private func invalidatePairedProfile() {
        pairedFitEpoch = UUID(); pairedFitTask?.cancel(); pairedFitTask = nil
        pairedProfile = nil; pairedReliability = 0
        fusedDecoder.invalidate(); pairedFilter.reset()
    }

    func launchPairedFit(primaryReliability: Double) {
        guard camera.dualTrackerRequested else { return }
        let data = pairedCalibration
        let epoch = pairedFitEpoch
        pairedFitTask?.cancel()
        pairedFitTask = Task { [weak self] in
            let candidate = await Task.detached(priority: .utility) { data.fit() }.value
            guard let self, !Task.isCancelled, self.pairedFitEpoch == epoch,
                  self.isReady, !self.calibrating else { return }
            self.pairedProfile = candidate; self.pairedReliability = primaryReliability
            DiagnosticLog.shared.info(.calibration, "paired_tracker_validation", [
                "valid": candidate != nil, "rmse": candidate?.rmse ?? -1,
                "worst_hit_rate": candidate?.reliability ?? 0,
                "compact_supported": candidate?.compact ?? false
            ])
        }
    }

    private func observeFused(time: Double, primary: [Double]?, primaryNeutral: Bool,
                              alternate: Observation?, duration: Double, tiles: [Tile]) {
        guard camera.dualTrackerRequested, let profile = pairedProfile,
              tiles.count != 9 || profile.compact else { fusedDecoder.invalidate(); return }
        guard let alternate, alternate.time == time, let raw = profile.predict(alternate) else {
            fusedDecoder.noteMissing(time: time); return
        }
        pairedFrames += 1
        let smoothed = pairedFilter.update(raw, time: time)
        guard let primary, (0...1).contains(raw.x), (0...1).contains(raw.y),
              pairedFilter.isStationary || pairedFilter.currentSpeed < 0.45 else {
            fusedDecoder.noteMissing(time: time); return
        }
        let uncertainty = CalibrationQuality.uncertainty(error: profile.rmse, jitter: pairedFilter.residualSpread)
        let masses = regions.enumerated().map { index, region in
            tiles[index].isEnabled ? region.mass(smoothed, sigma: uncertainty) : 0
        }
        let neutralMass = Region("neutral", 0, 0, 1, 0.36).mass(smoothed, sigma: uncertainty)
        let other = masses + [neutralMass, max(0, 1-masses.reduce(0,+)-neutralMass)]
        let scores = StreamingKeyDecoder.fuse([
            .init(family: camera.primaryFamily, scores: primary, reliability: pairedReliability, quality: 1),
            .init(family: camera.alternateFamily, scores: other, reliability: profile.reliability, quality: 1)
        ], keyCount: masses.count)
        if scores != nil { fusedFrames += 1 }
        // Conservative initial experiment: both trackers must witness neutral release.
        // Never reuse a primary-only movement witness as proof of secondary release.
        if fusedDecoder.update(time: time, layout: shadowGeneration, keyCount: masses.count,
                              scores: scores, anchorValid: isReady, released: false,
                              neutral: primaryNeutral && CalibrationQuality.isNeutral(raw),
                              dwell: max(0.58, duration)) != nil { fusedCandidates += 1 }
    }


    func startDesktop() {
        guard !desktopActive,!demo,!shadow,isReady,!machine.activity.ownsKeyboard,
              calibrationFailure == nil, !isPaused else {
            status = "Serve una calibrazione verificata, senza attività in corso."
            return
        }
        guard let board = NSApp.windows.first(where: { $0.identifier?.rawValue == "SguardoBoard" }),
              board.isVisible,!board.isMiniaturized else {
            status = "Apri la finestra principale di Sguardo prima di avviare il desktop."
            return
        }
        // Existing profile is accepted only for its currently verified window geometry.
        // No extrapolation to a different display, no automatic start after relaunch.
        handleWindowGeometryChange(window:board)
        guard isReady else { status = "Verifica la calibrazione nella finestra attuale."; return }
        if let failure = desktop.start(window:board,clicks:desktopClicks,dwell:desktopDwell,
                                      stop:{ [weak self] reason in self?.stopDesktop(reason:reason) }) {
            status = failure
            if !hasAccessibility { checkPermissions() }
            return
        }
        resetTracking(); advanceFrameFence()
        desktopActive = true; desktopProgress = 0
        status = "Desktop attivo. Sposta lo sguardo per armare il clic. Esc o mouse per fermare."
        DiagnosticLog.shared.info(.session,"desktop_started",["enabled":desktopClicks])
    }

    func stopDesktop(reason:String = "Controllo desktop fermato.") {
        guard desktopActive else { return }
        desktop.stop(); desktopActive = false; desktopProgress = 0
        advanceFrameFence(); resetTracking()
        status = reason
        DiagnosticLog.shared.info(.session,"desktop_stopped",[:])
    }

    private func receiveDesktop(_ o:Observation?,now:Double) {
        guard isReady,calibrationFailure == nil,!calibrating,!guidedActive,!motionActive else {
            stopDesktop(reason:"Mappatura non verificata."); return
        }
        guard let o,o.quality >= 0.55,(0...0.20).contains(now-o.time),
              o.features.count == FeatureLayout.count, baseline.count == FeatureLayout.count,
              o.features.allSatisfy(\.isFinite),
              FeatureLayout.poseIsMeasured(in:o.features,poseAvailable:o.poseAvailable) == calibration.poseMeasured,
              FeatureLayout.poseIndices.allSatisfy({ abs(o.features[$0]-baseline[$0]) < 0.14 }),
              let raw = calibration.predict(o.features) else {
            desktop.missing(); desktopProgress = 0; return
        }
        let p = driftTransform.apply(CalibrationMapping.correct(raw,gain:pursuitGainFactor,field:residualField))
        desktopProgress = desktop.observe(p,time:o.time,now:now)
    }

}
