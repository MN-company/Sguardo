import Foundation

/// What the app is doing, as one value.
///
/// This type exists because every failure of the last day was a *state* failure, not a maths
/// failure. The evidence is not an opinion, it is three logs:
///
/// 1. `calibrationPaused == true` while `pursuitActive == true`: the moving phase received no
///    frames, sat for thirteen seconds and then a watchdog ended it. `frames_seen: 0`.
/// 2. Four calibrations started in 700 ms: `beginCalibration` showed a white panel, the panel
///    resized the window, the resize restarted the calibration, which resized the window.
/// 3. The pose guard indexed a `baseline` whose length it had just rejected: the guard combined
///    two conditions, and the error branch used the indices the guard had refused.
///
/// The common cause is that the app had *seven* independent booleans (`calibrating`,
/// `isPaused`, `calibrationPaused`, `guidedActive`, `motionActive`, `pursuitActive`,
/// `driftAnchorDue`) plus an enum, and nothing prevented two of them from being true at once.
/// The combination "paused and moving" was simply representable, so one day it was reached.
///
/// The fix is to make the contradictory combinations *unrepresentable*. A single enum means
/// there is exactly one activity at a time; a paused calibration is a value of the flow rather
/// than a flag beside it. Nothing can be simultaneously paused and moving, because there is no
/// room in the type for it.
public enum Activity: Equatable, Sendable {
    /// Ordinary use: the keyboard is live, or waiting for a calibration.
    case idle

    /// A calibration flow, with its own stage.
    case calibrating(CalibrationStage)

    /// The moving-target check, on its own (the diagnostic, not the calibration step).
    case motionCheck

    /// The guided test.
    case guidedTest

    public enum CalibrationStage: Equatable, Sendable {
        /// Collecting the lattice, one point at a time.
        case grid(point: Int, total: Int)
        /// The saccade pass: lag and gain while the eyes move.
        case moving(progress: Double)
        /// Re-verifying the saved calibration on the three drift anchors.
        case drift(anchor: Int, total: Int)
        /// The independent verification, on targets the fit never saw.
        case verifying(point: Int, total: Int)
    }

    /// True for anything that owns the camera and suppresses keyboard selection.
    public var ownsKeyboard: Bool {
        switch self {
        case .idle: return false
        case .calibrating, .motionCheck, .guidedTest: return true
        }
    }

    /// True when the flow is a calibration (as opposed to the separate diagnostics).
    public var isCalibration: Bool {
        if case .calibrating = self { return true }
        return false
    }

    /// True when the board must draw a target the user follows.
    ///
    /// One predicate, because there were four. The view asked `calibrating`, the guided test
    /// asked `guidedActive`, the motion check asked `motionActive`, and Escape asked something
    /// else again. When the calibration overlay was rewritten to be gated on `calibrating` alone,
    /// the guided test and the motion check silently lost their target: the app said "look at
    /// each point" with nothing on screen. The audit found it; the composition checks could not,
    /// because they drive the model and never the view.
    public var drawsStimulus: Bool {
        switch self {
        case .idle: return false
        case .guidedTest, .motionCheck: return true
        case .calibrating: return true
        }
    }

    /// True when Escape should leave the flow.
    ///
    /// Not "the flow is a calibration": Escape during a guided test or the motion check used to
    /// do nothing at all, leaving the user in a flow whose only exit was a tile they could not
    /// reach because no keys were drawn.
    public var isAbortable: Bool { ownsKeyboard }

    public var stage: CalibrationStage? {
        if case .calibrating(let stage) = self { return stage }
        return nil
    }

    /// How far through the whole calibration the user is, 0...1, or nil outside one.
    ///
    /// Lives here rather than in the view so there is exactly one definition of the weighting.
    /// It is deliberately monotone: the bar must never go backwards, because a user reading a
    /// regression understands it as "it restarted", which is the doubt this whole overlay is
    /// built to remove. The moving phase and the verification therefore occupy the top of the
    /// scale rather than restarting it.
    public var overallProgress: Double? {
        switch stage {
        case .grid(let point, let total):
            guard total > 0 else { return nil }
            return 0.75 * Double(point) / Double(total)
        case .moving(let progress):
            return 0.75 + 0.10 * min(1, max(0, progress))
        case .verifying(let point, let total):
            guard total > 0 else { return nil }
            return 0.85 + 0.15 * Double(point) / Double(total)
        case .drift(let anchor, let total):
            guard total > 0 else { return nil }
            return Double(anchor) / Double(total)
        case nil:
            return nil
        }
    }

    /// The name used in the log and the status line.
    public var label: String {
        switch self {
        case .idle: return "idle"
        case .motionCheck: return "motion"
        case .guidedTest: return "guided"
        case .calibrating(let stage):
            switch stage {
            case .grid: return "grid"
            case .moving: return "moving"
            case .drift: return "drift"
            case .verifying: return "verification"
            }
        }
    }
}

/// Where the gaze mapping came from, and whether it may be used.
///
/// Separate from `Activity` on purpose: this is a property of the *model*, not of the flow. A
/// calibration that finishes moves this to `.ready`; aborting moves it to `.verifyingSaved` or
/// `.needsCalibration`. Selection reads only this, so "may I fire a key" has one answer from one
/// place instead of being inferred from several flags.
public enum MappingState: Equatable, Sendable {
    /// No usable mapping. Selection must not happen at all.
    case unavailable
    /// The model exists but has not been checked against this session's geometry.
    case unverified
    /// Checked, or freshly calibrated for the geometry in force.
    case ready

    public var allowsSelection: Bool { self == .ready }

    /// True when a key may fire *without* a usable mapping.
    ///
    /// The calibration page exists precisely for "the mapping is not usable": it offers
    /// Verifica rapida, Ricalibra, Regolazioni. Gating selection on a ready mapping made that
    /// page a dead end — the tiles highlighted and never fired, so the only way to re-calibrate
    /// was the Terminal. A repair page must work when the thing it repairs is broken.
    public var allowsSelectionWithoutMapping: Bool { self != .ready }
}

/// A calibration that the user asked to pause.
///
/// This is a *value inside* the calibration, not a flag beside it: a pause can only exist while
/// calibrating, and resuming must restore the stage that was interrupted. Making it a field of
/// the flow is what prevents "paused" from outliving the thing it paused.
public struct PauseState: Equatable, Sendable {
    public private(set) var pausedAt: Activity.CalibrationStage?

    public init() {}

    public var isPaused: Bool { pausedAt != nil }

    /// Pauses the given stage. Idempotent: pausing twice keeps the first stage, which is the
    /// one to return to.
    public mutating func pause(_ stage: Activity.CalibrationStage) {
        guard pausedAt == nil else { return }
        pausedAt = stage
    }

    /// Ends the pause and returns the stage to rebuild, or nil when there was no pause.
    public mutating func resume() -> Activity.CalibrationStage? {
        defer { pausedAt = nil }
        return pausedAt
    }

    public mutating func clear() { pausedAt = nil }
}

/// The one object that owns the app's activity and handles transitions.
///
/// Deliberately not a class and deliberately without side effects: it decides what the next state
/// is, and the caller performs the effects. That makes every transition testable in a way the app
/// is not — the reason the state bugs of this session survived is that they were only reachable
/// through a live camera, a real window and a running clock.
public struct ActivityMachine: Equatable, Sendable {

    public private(set) var activity: Activity = .idle
    public private(set) var mapping: MappingState = .unavailable
    public private(set) var pause = PauseState()
    /// True while the window is frontmost. Frames are dropped when false.
    public private(set) var foreground = true

    public init(activity: Activity = .idle,
                mapping: MappingState = .unavailable,
                foreground: Bool = true) {
        self.activity = activity
        self.mapping = mapping
        self.foreground = foreground
    }

    // MARK: - Queries

    /// May the keyboard select a tile right now?
    ///
    /// One question, one place. The app used to derive this from `readiness`, `calibrating`,
    /// `isPaused` and `foreground` at four different sites, and they could disagree.
    public var allowsSelection: Bool {
        guard mapping.allowsSelection, !activity.ownsKeyboard, foreground else { return false }
        return !pause.isPaused
    }

    /// May a frame be consumed by the collectors?
    public var consumesFrames: Bool {
        foreground && !pause.isPaused
    }

    public var isPaused: Bool { pause.isPaused }

    /// The stage to display while paused, so the UI can keep showing where the user will return.
    public var pausedStage: Activity.CalibrationStage? { pause.pausedAt }

    // MARK: - Transitions

    /// Starts a calibration. Refused while one is already running, which is the loop that
    /// started four calibrations in 700 ms: `beginCalibration` called `beginCalibration`.
    public mutating func startCalibration() -> Bool {
        // Not `!isCalibration` alone: the guided test and the motion check also own the camera,
        // and starting a calibration underneath one of them would give two collectors the same
        // frames. Caught by the activity checks, not by a live session.
        guard !activity.ownsKeyboard else { return false }
        activity = .calibrating(.grid(point: 0, total: 0))
        pause.clear()
        return true
    }

    /// Advances to a stage. Only valid from inside a calibration.
    public mutating func enter(_ stage: Activity.CalibrationStage) -> Bool {
        guard activity.isCalibration, !pause.isPaused else { return false }
        activity = .calibrating(stage)
        return true
    }

    /// Moves to the moving phase, which requires a mapping: the phase measures the mapping, so
    /// running it before the fit is not a slower path, it is a meaningless one. This was bug 1.
    public mutating func startMovingPhase() -> Bool {
        guard activity.isCalibration, mapping != .unavailable else { return false }
        return enter(.moving(progress: 0))
    }

    public mutating func startMotionCheck() -> Bool {
        guard !activity.ownsKeyboard else { return false }
        activity = .motionCheck
        pause.clear()
        return true
    }

    public mutating func startGuidedTest() -> Bool {
        guard !activity.ownsKeyboard else { return false }
        activity = .guidedTest
        pause.clear()
        return true
    }

    /// Pauses whatever calibration stage is running. No-op outside a calibration.
    @discardableResult
    public mutating func pauseCalibration() -> Bool {
        guard let stage = activity.stage, !pause.isPaused else { return false }
        pause.pause(stage)
        return true
    }

    /// Resumes, returning the stage the caller must rebuild. The caller restarts that stage from
    /// the beginning: samples either side of a break describe two different bodies.
    @discardableResult
    public mutating func resumeCalibration() -> Activity.CalibrationStage? {
        guard activity.isCalibration else { return nil }
        return pause.resume()
    }

    /// Ends a calibration, whatever its stage, and states what the mapping is worth afterwards.
    ///
    /// `savedMappingAvailable` decides between "there is something to verify" and "there is
    /// nothing": the app used to decide that by re-reading the disk inside the abort path, which
    /// is why an aborted calibration could leave selection enabled on a stale profile.
    public mutating func endCalibration(savedMappingAvailable: Bool) {
        guard activity.isCalibration else { return }
        // Order matters and the fuzzer proved it: clearing the activity *before* touching the
        // mapping is what stops the machine from ever being "in a moving phase with no mapping".
        // The other order leaves a window in which the activity still names the phase while the
        // mapping says there is none.
        pause.clear()
        activity = .idle
        mapping = savedMappingAvailable ? .unverified : .unavailable
    }

    /// The calibration finished. The mapping is now ready for this geometry.
    ///
    /// Refused unless a calibration is actually running: a stray call would otherwise end
    /// whatever flow was in progress and declare a mapping ready that had just been aborted.
    public mutating func finishCalibration() {
        guard activity.isCalibration, !pause.isPaused else { return }
        activity = .idle
        pause.clear()
        mapping = .ready
    }

    /// Ends any flow and leaves the mapping as it is.
    public mutating func endFlow() {
        activity = .idle
        pause.clear()
    }

    public mutating func setForeground(_ active: Bool) {
        foreground = active
    }

    /// Sets the mapping's worth, keeping the machine self-consistent.
    ///
    /// A moving phase cannot outlive its mapping: if the mapping becomes unavailable while the
    /// phase is running (an abort, a failed re-check), the phase ends with it. The fuzzer found
    /// this as an invariant violation after 136 random sequences — the kind of combination a
    /// hand-written test does not imagine and a real session eventually reaches.
    public mutating func setMapping(_ state: MappingState) {
        mapping = state
        guard state == .unavailable else { return }
        if case .calibrating(.moving) = activity {
            pause.clear()
            activity = .idle
        }
    }

    /// Whether a geometry change must restart the calibration.
    ///
    /// Only when samples exist that were tied to the old geometry, and never twice within a
    /// second. The white panel a calibration shows is itself a resize, and the guard that allowed
    /// "nothing collected yet, so moving is harmless" let the restart cause its own trigger —
    /// four calibrations in 700 ms, from the log.
    public func shouldRestartForGeometry(samplesCollected: Bool, sinceLastRestart: Double) -> Bool {
        guard activity.isCalibration else { return false }
        guard samplesCollected else { return false }
        return sinceLastRestart > 1.0
    }
}

/// Which derived booleans the app exposes for a given machine state.
///
/// Living here rather than in the view model means the mapping from state to flags is a pure
/// function with its own tests, instead of five `didSet` observers that can drift from the state
/// they are supposed to describe.
public struct DerivedState: Equatable, Sendable {
    public var calibrating: Bool
    public var calibrationPaused: Bool
    public var pursuitActive: Bool
    public var motionActive: Bool
    public var guidedActive: Bool

    public init(_ machine: ActivityMachine) {
        calibrating = machine.activity.isCalibration
        calibrationPaused = machine.isPaused
        if case .calibrating(.moving) = machine.activity {
            pursuitActive = true
        } else {
            pursuitActive = false
        }
        if case .motionCheck = machine.activity {
            motionActive = true
        } else {
            motionActive = false
        }
        if case .guidedTest = machine.activity {
            guidedActive = true
        } else {
            guidedActive = false
        }
    }

    /// The machine state corresponding to a set of flags, for the moment when old code still
    /// assigns them. This is the bridge that keeps one authority while the call sites migrate:
    /// a write to any flag is funnelled through here, so the set stays consistent by construction.
    public static func reconciled(frame: CalledFrom) -> Activity {
        switch frame {
        case .guided: return .guidedTest
        case .motion: return .motionCheck
        case .calibration: return .calibrating(.grid(point: 0, total: 0))
        }
    }

    public enum CalledFrom: Sendable { case calibration, motion, guided }
}
