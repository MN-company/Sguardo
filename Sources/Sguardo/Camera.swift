import AVFoundation
import GazeVision
import GazeCore

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let session=AVCaptureSession()
    private let queue=DispatchQueue(label:"sguardo.camera",qos:.userInitiated)
    var onSample: ((Observation?, Observation?, Double?) -> Void)?
    var onStatus: ((String)->Void)?
    /// Fired when automatic recovery has given up, so the UI can offer a reachable retry.
    var onNeedsManualRetry: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var retry: DispatchWorkItem?
    private var attempts = 0
    private var lastFrame = 0.0
    private var reportedFrames = false
    private var lastTimingLog = 0.0
    private var watchdog: DispatchSourceTimer?
    private var requested = false
    private var interrupted = false
    private var irisTracker: IrisLandmarks?
    private var shadowIrisTracker: IrisLandmarks?
    let dualTrackerRequested: Bool
    var primaryFamily: String { usesExperimentalIris ? "mediapipe" : "vision" }
    var alternateFamily: String { usesExperimentalIris ? "vision" : "mediapipe" }
    static let irisPreferenceKey = "useMediaPipeOnNextLaunch"
    static let multiFacePreferenceKey = SguardoSettings.acceptMultipleFaces
    static let eyeRefinementKey = SguardoSettings.eyeRefinement
    private(set) var lastRefinement = false
    private let arguments: [String]
    private let preferredRuntime: URL?
    private let preferredHeight: Int
    private let visionRefinement: Bool
    private let visionPose: Bool
    private let visionLargestFace: Bool
    var profileFingerprint: String {
        if usesExperimentalIris { return "mediapipe-c-1.3.0/feature12/height=\(preferredHeight)" }
        return "vision/feature12/height=\(preferredHeight)/refine=\(visionRefinement)/pose=\(visionPose)/largest=\(visionLargestFace)"
    }

    /// Where the experimental runtime lives. Inside the bundle first (that is what a user
    /// actually has installed), then next to the project for a `swift run` session.
    static var installedRuntime: URL? {
        let files = ["libmediapipe.dylib", "face_landmarker.task"]
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("mediapipe", isDirectory: true))
        }
        candidates.append(Bundle.main.bundleURL.deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("runtime/mediapipe", isDirectory: true))
        return candidates.first { directory in
            files.allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path) }
        }
    }

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.arguments = arguments
        dualTrackerRequested = arguments.contains("--dual-tracker-shadow")
        let defaults = UserDefaults.standard
        visionRefinement = defaults.object(forKey: Self.eyeRefinementKey) == nil ? true : defaults.bool(forKey: Self.eyeRefinementKey)
        visionPose = defaults.bool(forKey: VisionLandmarks.poseFromRectanglesKey)
        visionLargestFace = !arguments.contains("--dual-tracker-shadow") && defaults.bool(forKey: Self.multiFacePreferenceKey)
        if let i = arguments.firstIndex(of: "--capture-size"), arguments.indices.contains(i+1),
           let h = Int(arguments[i+1]), [480,720,1080].contains(h) { preferredHeight = h }
        else { preferredHeight = 720 }
        preferredRuntime = Bundle.main.bundleIdentifier == "local.sguardo.prototype"
            && UserDefaults.standard.bool(forKey: Self.irisPreferenceKey) ? Self.installedRuntime : nil
        super.init()
    }

    var usesExperimentalIris: Bool { arguments.contains("--iris-runtime") || preferredRuntime != nil }

    @MainActor var calibrationProfile: CalibrationStore.Profile? {
        guard Bundle.main.bundleIdentifier == "local.sguardo.prototype",
              !arguments.contains("--iris-runtime"), !arguments.contains("--capture-size") else { return nil }
        return usesExperimentalIris ? .mediaPipe : .vision
    }

    private var irisRuntime: URL? {
        guard let index = arguments.firstIndex(of: "--iris-runtime") else { return preferredRuntime }
        guard
              index + 1 < arguments.count,
              arguments[index + 1].hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    func start() {
        queue.async {
            guard !self.requested else { return }
            self.requested = true
            self.observeSession()
            self.authorize()
        }
    }

    private func authorize() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                self?.queue.async { self?.authorize() }
            }
        case .denied:
            onStatus?("Webcam negata. Apri Impostazioni di Sistema → Privacy e sicurezza → Fotocamera.")
            DiagnosticLog.shared.error(.camera, "permission_denied", ["status": "denied"])
        default:
            onStatus?("Accesso webcam limitato da macOS.")
            DiagnosticLog.shared.error(.camera, "permission_restricted",
                                       ["raw": AVCaptureDevice.authorizationStatus(for: .video).rawValue])
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification,
                     AVCaptureSession.interruptionEndedNotification] {
            observers.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] note in
                self?.queue.async {
                    guard let self else { return }
                    self.onSample?(nil, nil, nil)
                    switch note.name {
                    case AVCaptureSession.wasInterruptedNotification:
                        self.interrupted = true
                        self.onStatus?("Webcam interrotta. Attendo che torni disponibile.")
                    case AVCaptureSession.interruptionEndedNotification:
                        self.interrupted = false
                        self.scheduleRecovery()
                    default:
                        self.scheduleRecovery()
                    }
                }
            })
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, !self.interrupted,
                  ProcessInfo.processInfo.systemUptime - self.lastFrame > 4 else { return }
            // A session that already stopped is the most likely failure, and the previous
            // guard (`session.isRunning`) skipped exactly that case: the watchdog stayed
            // silent forever and a dead camera was never retried. Only `interrupted` — a
            // system pause we are told about — is a reason to wait.
            self.scheduleRecovery()
        }
        timer.resume()
        watchdog = timer
    }

    private func scheduleRecovery() {
        onSample?(nil, nil, nil)
        guard retry == nil, !interrupted,
              AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        guard attempts < 3 else {
            if session.isRunning { session.stopRunning() }
            onStatus?("Tracking non disponibile dopo 3 tentativi. Usa Riprova webcam.")
            // Say it where the user can act: the recovery tile is on the System page, which
            // is reachable with the gaze even when the camera is dead.
            onNeedsManualRetry?()
            return
        }
        attempts += 1
        onStatus?("Ripristino webcam, tentativo \(attempts) di 3…")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            guard !self.interrupted else { return }
            self.configure()
        }
        retry = work
        queue.asyncAfter(deadline: .now() + Double(attempts), execute: work)
    }

    func retryManually() {
        queue.async {
            self.retry?.cancel()
            self.retry = nil
            self.attempts = 0
            self.authorize()
        }
    }

    private func configure() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        if session.isRunning { session.stopRunning() }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) else {
            DiagnosticLog.shared.error(.camera, "device_not_found", ["attempts": attempts])
            scheduleRecovery()
            return
        }
        if usesExperimentalIris {
            guard let irisRuntime else {
                onStatus?("MediaPipe richiede il percorso assoluto della cartella runtime.")
                return
            }
            do {
                irisTracker = nil
                irisTracker = try IrisLandmarks(runtimeDirectory: irisRuntime)
            } catch {
                DiagnosticLog.shared.failure(.camera, "mediapipe_init_failed", error,
                                             ["runtime": irisRuntime.path])
                onStatus?("MediaPipe non disponibile. Controlla runtime e modello, oppure riapri con Vision.")
                return
            }
        }
        shadowIrisTracker = nil
        if dualTrackerRequested && !usesExperimentalIris {
            let path: URL?
            if let i = arguments.firstIndex(of: "--shadow-iris-runtime"),
               arguments.indices.contains(i+1), arguments[i+1].hasPrefix("/") {
                path = URL(fileURLWithPath: arguments[i+1], isDirectory: true)
            } else { path = Self.installedRuntime }
            if let path {
                do { shadowIrisTracker = try IrisLandmarks(runtimeDirectory: path) }
                catch { DiagnosticLog.shared.failure(.camera, "shadow_tracker_failed", error) }
            } else {
                DiagnosticLog.shared.warning(.camera, "shadow_tracker_unavailable")
            }
        }
        do {
            try attach(device)
            lastFrame = ProcessInfo.processInfo.systemUptime
            reportedFrames = false
            session.startRunning()
            if !session.isRunning { scheduleRecovery() }
            // Order measured to matter: the device format pinned before startRunning is
            // re-negotiated back to the preset's 1080p choice; pinned now, it holds.
            pinPreferredFormat(device)
        } catch {
            DiagnosticLog.shared.failure(.camera, "session_start_failed", error,
                                         ["device": device.localizedName, "attempts": attempts])
            scheduleRecovery()
        }
    }

    private func attach(_ device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        // 720p, not 1080p. Measured on this machine: Vision costs 4-7 ms at 640x480, 10-16 ms
        // at 1280x720, 22-65 ms at 1920x1080. A 30 fps budget is 33 ms, so 1080p leaves no
        // room for the refinement pass, while 720p doubles the pixels on the iris (eye width
        // ~110 px at VGA, ~220 at 720p) and still fits with margin.
        let wanted: AVCaptureSession.Preset = preferredHeight == 1080 ? .hd1920x1080 : (preferredHeight == 480 ? .vga640x480 : .hd1280x720)
        if session.canSetSessionPreset(wanted) {
            session.sessionPreset = wanted
        } else if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input) else { throw CameraSetupError.configuration }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw CameraSetupError.configuration }
        session.addOutput(output)
    }

    /// Pins the 1280x720 sensor format once the session is already running.
    ///
    /// The preset alone does not decide the device format: on this FaceTime HD the
    /// `.hd1280x720` preset selects the 1920x1080 sensor format and delivers 1080p buffers
    /// (measured, probe + the `stream_started` log of every session: width 1920). Vision then
    /// pays the 1080p cost the attach comment rules out. Measured pinning times: before the
    /// input or before `startRunning`, the setting sticks until the session commits and the
    /// negotiation returns 1080p; pinning *after* `startRunning` holds 1280x720 at the same
    /// 30 fps. The first frame logs the dimensions that actually arrive, so a device or macOS
    /// update that changes the negotiation says so instead of drifting silently.
    func pinPreferredFormat(_ device: AVCaptureDevice) {
        let preferredWidth = preferredHeight == 1080 ? 1920 : (preferredHeight == 480 ? 640 : 1280)
        guard let hd = device.formats.first(where: {
            let d = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            return d.width == Int32(preferredWidth) && d.height == Int32(preferredHeight) &&
                $0.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }) else {
            DiagnosticLog.shared.warning(.camera, "format_pin_missing", ["requested_height": preferredHeight, "resolution": "preset fallback"])
            return
        }
        do {
            try device.lockForConfiguration()
            device.activeFormat = hd
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            device.unlockForConfiguration()
        } catch {
            // Keep the preset's choice rather than failing the camera: the delivered
            // dimensions are logged on the first frame either way.
            DiagnosticLog.shared.warning(.camera, "format_pin_failed", ["error": error.localizedDescription])
        }
    }

    private enum CameraSetupError: Error { case configuration }

    func captureOutput(_ output: AVCaptureOutput,didOutput sample: CMSampleBuffer,from connection: AVCaptureConnection) {
        guard !interrupted, session.outputs.contains(where: { $0 === output }), retry == nil else { return }
        let arrival = ProcessInfo.processInfo.systemUptime
        let first = !reportedFrames || arrival - lastFrame > 3 || attempts > 0
        lastFrame = arrival
        guard let clock = session.synchronizationClock else {
            DiagnosticLog.shared.warning(.camera, "no_sync_clock")
            onSample?(nil, nil, nil); return
        }
        let age = CMTimeSubtract(CMClockGetTime(clock), sample.presentationTimeStamp).seconds
        guard age.isFinite, age >= -0.02 else { onSample?(nil, nil, nil); return }
        let t = arrival - max(0, age)
        guard age < 0.25, let buffer = CMSampleBufferGetImageBuffer(sample) else {
            onSample?(nil, nil, t)
            return
        }
        let observation: Observation?
        if usesExperimentalIris {
            guard let irisTracker else { return }
            do {
                observation = try irisTracker.observation(in: buffer, time: t)
            } catch {
                DiagnosticLog.shared.failure(.camera, "iris_frame_failed", error)
                scheduleRecovery()
                return
            }
        } else {
            observation = visionObservation(in: buffer, time: t)
        }
        if first {
            reportedFrames = true
            DiagnosticLog.shared.info(.camera, "stream_started", [
                "width": CVPixelBufferGetWidth(buffer),
                "height": CVPixelBufferGetHeight(buffer),
                "requested_height": preferredHeight,
                "age_ms": (age * 1000).rounded(),
                "tracker": usesExperimentalIris ? "mediapipe" : "vision"
            ])
            attempts = 0
            onStatus?(usesExperimentalIris ? "Webcam locale attiva · MediaPipe sperimentale." : "Webcam locale attiva · Vision.")
        }
        var alternate: Observation?
        if dualTrackerRequested {
            if usesExperimentalIris { alternate = visionObservation(in: buffer, time: t) }
            else if let tracker = shadowIrisTracker {
                do { alternate = try tracker.observation(in: buffer, time: t) }
                catch {
                    DiagnosticLog.shared.failure(.camera, "shadow_tracker_failed", error)
                    shadowIrisTracker = nil
                }
            }
        }
        let finished = ProcessInfo.processInfo.systemUptime
        if finished - lastTimingLog >= 1 {
            lastTimingLog = finished
            DiagnosticLog.shared.detail(.camera, "frame_timing", [
                "capture_age_ms": (max(0, arrival - t) * 1000).rounded(),
                "processing_ms": (max(0, finished - arrival) * 1000).rounded(),
                "capture_to_delivery_ms": (max(0, finished - t) * 1000).rounded()
            ])
        }
        onSample?(observation, alternate, t)
    }

    private func visionObservation(in buffer: CVPixelBuffer, time t: Double) -> Observation? {
        let observation: Observation?
        let coarse = VisionLandmarks.observation(
            in: buffer, time: t,
            preferLargestFace: visionLargestFace,
            poseFromRectangles: visionPose
        )
        // Second pass on a tight, upscaled crop of the eyes. It can only add detail:
        // if it finds nothing usable the coarse observation is returned unchanged.
        if let coarse, visionRefinement {
            let refined = RefinedLandmarks.refine(face: coarse, in: buffer, time: t)
            observation = refined.observation
            lastRefinement = refined.refined
        } else {
            observation = coarse
            lastRefinement = false
        }
        return observation
    }
}
