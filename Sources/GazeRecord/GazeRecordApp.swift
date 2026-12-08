import AVFoundation
import AppKit
import Foundation
import GazeCore
import SwiftUI

// Deliberately separate from Sguardo. The production app never records frames.
// This experiment writes a local video and a matching target manifest only after consent.
private struct Fixation: Codable {
    let start: Double
    let end: Double
    let x: Double
    let y: Double
    let phase: String
}
private struct Manifest: Encodable {
    let schema = 1
    let orientation: UInt32 = 1
    let width: Int
    let height: Int
    let boardWidth: Double
    let boardHeight: Double
    let encodedFrames: Int
    let droppedFrames: Int
    let fixations: [Fixation]
    let note = "Host-clock alignment of target updates and camera PTS; not optical timing. H264 video, no audio."
}
private struct CaptureSummary {
    let origin: Double
    let width: Int
    let height: Int
    let frames: Int
    let dropped: Int
    let lastTime: Double
}

/// Queue-confined writer. The UI never touches AVCapture/AVAssetWriter objects.
private final class RecordingCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let queue = DispatchQueue(label: "sguardo.research.capture", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let url: URL
    private let first: (Double) -> Void
    private let failed: (String) -> Void
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var origin: Double?, firstPTS: CMTime?
    private var width = 0, height = 0, frames = 0, dropped = 0
    private var lastTime = 0.0
    private var running = false
    private var cancelled = false
    private var startupTimeout: DispatchWorkItem?

    init(url: URL, first: @escaping (Double) -> Void, failed: @escaping (String) -> Void) {
        self.url = url; self.first = first; self.failed = failed; super.init()
    }

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            self.queue.async {
                guard !self.cancelled else { return }
                guard granted else { self.failed("Permesso fotocamera negato."); return }
                self.configure()
            }
        }
    }
    private func configure() {
        guard !running else { return }
        guard let device = AVCaptureDevice.default(for: .video) else { failed("Webcam assente."); return }
        do {
            let deviceInput = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            session.beginConfiguration()
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            guard session.canAddInput(deviceInput), session.canAddOutput(output) else {
                session.commitConfiguration(); failed("Impossibile configurare la webcam."); return
            }
            session.addInput(deviceInput); session.addOutput(output); session.commitConfiguration()
            if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false; connection.isVideoMirrored = false
            }
            running = true; session.startRunning()
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.running, self.origin == nil else { return }
                self.abort("Nessun fotogramma valido entro 10 secondi.")
            }
            startupTimeout = timeout; queue.asyncAfter(deadline: .now()+10, execute: timeout)
        } catch { abort(error.localizedDescription) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard running, let buffer = CMSampleBufferGetImageBuffer(sample), let clock = session.synchronizationClock else { return }
        let pts = sample.presentationTimeStamp
        let age = CMTimeSubtract(CMClockGetTime(clock), pts).seconds
        guard age.isFinite, age >= -0.02, age < 1 else { dropped += 1; return }
        let captureHost = ProcessInfo.processInfo.systemUptime - max(0,age)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        if writer == nil {
            do {
                let a = try AVAssetWriter(outputURL: url, fileType: .mov)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: w, AVVideoHeightKey: h,
                    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000,
                                                       AVVideoAllowFrameReorderingKey: false]
                ], sourceFormatHint: CMSampleBufferGetFormatDescription(sample))
                input.expectsMediaDataInRealTime = true
                guard a.canAdd(input) else { abort("Encoder non disponibile."); return }
                a.add(input)
                guard a.startWriting() else { abort(a.error?.localizedDescription ?? "Encoder non avviato."); return }
                a.startSession(atSourceTime: pts)
                self.writer = a; self.input = input; width = w; height = h; firstPTS = pts
            } catch { abort(error.localizedDescription); return }
        }
        guard w == width, h == height else { abort("Risoluzione cambiata durante l'acquisizione."); return }
        guard let writer, let input, let firstPTS, writer.status == .writing else {
            abort(writer?.error?.localizedDescription ?? "Scrittura video interrotta."); return
        }
        guard input.isReadyForMoreMediaData else { dropped += 1; return }
        guard input.append(sample) else { abort(writer.error?.localizedDescription ?? "Frame rifiutato dall'encoder."); return }
        let relative = CMTimeSubtract(pts, firstPTS).seconds
        if origin == nil {
            // Replay subtracts the first encoded PTS, so match that exact time (even if the
            // writer dropped a frame before its first successful append).
            origin = captureHost; self.firstPTS = pts; startupTimeout?.cancel(); first(captureHost)
        }
        lastTime = max(0, relative); frames += 1
    }
    func captureOutput(_ output: AVCaptureOutput, didDrop sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        dropped += 1
    }

    func finish(_ done: @escaping (Result<CaptureSummary, Error>) -> Void) {
        queue.async {
            guard self.running else { done(.failure(self.error("Acquisizione non attiva."))); return }
            self.running = false; self.startupTimeout?.cancel(); self.session.stopRunning()
            guard let writer = self.writer, let input = self.input, let origin = self.origin, self.frames > 0 else {
                done(.failure(self.error("Nessun video valido."))); return
            }
            let result = CaptureSummary(origin: origin, width: self.width, height: self.height,
                                        frames: self.frames, dropped: self.dropped, lastTime: self.lastTime)
            input.markAsFinished()
            writer.finishWriting {
                guard writer.status == .completed else {
                    done(.failure(writer.error ?? self.error("Video incompleto."))); return
                }
                do { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: self.url.path) }
                catch { done(.failure(error)); return }
                done(.success(result))
            }
        }
    }
    func cancel() { queue.async { self.cancelled = true; self.abort(nil) } }
    private func error(_ message: String) -> NSError {
        NSError(domain: "gaze-record", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func abort(_ message: String?) {
        running = false; startupTimeout?.cancel()
        if session.isRunning { session.stopRunning() }
        writer?.cancelWriting()
        try? FileManager.default.removeItem(at: url)
        if let message { failed(message) }
    }
}

@MainActor private final class Controller: ObservableObject {
    enum Phase { case idle, starting, recording, finishing, done, failed }
    @Published var phase = Phase.idle
    @Published var target: Point?
    @Published var status = "Sessione sperimentale locale. Nessuna registrazione prima del consenso."
    @Published var progress = ""
    private var capture: RecordingCapture?
    private var directory: URL?
    private var task: Task<Void, Never>?
    private var origin = 0.0
    private var intervals: [Fixation] = []
    private var epoch = UUID()
    // Fixed board; keep the window on the same display and don't move it during recording.
    let boardWidth = 960.0, boardHeight = 640.0
    private let settle = 0.8, hold = 1.1

    func start() {
        guard phase == .idle || phase == .done || phase == .failed else { return }
        let manager = FileManager.default
        let root = manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Sguardo/ResearchSessions", isDirectory: true)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch { phase = .failed; status = error.localizedDescription; return }
        directory = folder; intervals = []; phase = .starting; status = "Apertura webcam…"; epoch = UUID()
        let run = epoch
        let camera = RecordingCapture(url: folder.appendingPathComponent("session.mov"), first: { [weak self] origin in
            Task { @MainActor in
                guard let self, self.epoch == run, self.phase == .starting else { return }
                self.origin = origin; self.runTargets(run: run)
            }
        }, failed: { [weak self] reason in
            Task { @MainActor in
                guard let self, self.epoch == run else { return }
                self.fail(reason)
            }
        })
        capture = camera; camera.start()
    }
    private func runTargets(run: UUID) {
        phase = .recording
        let grid = CalibrationQuality.calibrationGrid
        let training = ExperimentalCalibration.nestedOrder(grid).map { grid[$0] }
        let validation = CalibrationQuality.targets + [Point(0.35,0.41), Point(0.65,0.41), Point(0.35,0.70),
                                                        Point(0.65,0.70), Point(0.50,0.61), Point(0.35,0.88),
                                                        Point(0.65,0.88), Point(0.50,0.30)]
        let schedule = training.map { ($0, "calibration") } + validation.map { ($0, "validation") }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            for (i, entry) in schedule.enumerated() {
                guard !Task.isCancelled, self.epoch == run else { return }
                self.target = entry.0; self.progress = "\(i+1)/\(schedule.count)"; self.status = "Guarda il punto. Mantieni la testa in una posizione naturale."
                try? await Task.sleep(nanoseconds: UInt64(self.settle * 1e9))
                guard !Task.isCancelled, self.epoch == run else { return }
                let start = ProcessInfo.processInfo.systemUptime - self.origin
                try? await Task.sleep(nanoseconds: UInt64(self.hold * 1e9))
                guard !Task.isCancelled, self.epoch == run else { return }
                let end = ProcessInfo.processInfo.systemUptime - self.origin
                self.intervals.append(Fixation(start: start, end: end, x: entry.0.x, y: entry.0.y, phase: entry.1))
            }
            self.target = nil; self.phase = .finishing; self.status = "Salvataggio locale…"
            // Keep a tail after the last interval so its final frames reach the movie.
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, self.epoch == run else { return }
            self.capture?.finish { [weak self] result in
                Task { @MainActor in
                    guard let self, self.epoch == run else { return }
                    self.complete(result)
                }
            }
        }
    }
    private func complete(_ result: Result<CaptureSummary, Error>) {
        do {
            let s = try result.get()
            guard let directory, intervals.count == 63, let last = intervals.last,
                  s.lastTime >= last.end else { throw NSError(domain: "gaze-record", code: 2, userInfo: [NSLocalizedDescriptionKey: "Video o manifest incompleto."]) }
            let manifest = Manifest(width: s.width, height: s.height, boardWidth: boardWidth, boardHeight: boardHeight,
                                    encodedFrames: s.frames, droppedFrames: s.dropped, fixations: intervals)
            let url = directory.appendingPathComponent("fixations.json")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            phase = .done; status = "Sessione salvata: \(directory.path)"; capture = nil
        } catch { fail(error.localizedDescription) }
    }
    func cancel() {
        guard phase == .starting || phase == .recording else { return }
        epoch = UUID(); task?.cancel(); capture?.cancel(); capture = nil; target = nil
        phase = .failed; status = "Sessione annullata. Nessun manifest valido."
    }
    private func fail(_ reason: String) {
        epoch = UUID(); task?.cancel(); capture?.cancel(); capture = nil; target = nil
        phase = .failed; status = reason + " — sessione non valida."
    }
    func reveal() { if let directory { NSWorkspace.shared.activateFileViewerSelecting([directory]) } }
}

@main @MainActor struct GazeRecordApp: App {
    @StateObject private var controller = Controller()
    var body: some Scene {
        WindowGroup("Sguardo — registrazione sperimentale") {
            GeometryReader { geometry in
                ZStack {
                    Color.white
                    if let p = controller.target {
                        Circle().fill(.black).frame(width: 20, height: 20)
                            .position(x: p.x * geometry.size.width, y: p.y * geometry.size.height)
                        Text(controller.progress).foregroundStyle(.secondary).font(.caption)
                            .position(x: p.x * geometry.size.width, y: min(geometry.size.height-20,p.y * geometry.size.height+28))
                    } else {
                        VStack(spacing: 18) {
                            Text("Sguardo — laboratorio locale").font(.title2)
                            Text(controller.status).multilineTextAlignment(.center).textSelection(.enabled)
                            if controller.phase == .idle || controller.phase == .done || controller.phase == .failed {
                                Text("Verrà salvato un video identificabile del volto, senza audio, solo sul Mac. Non verrà inviato né incluso in Git. Tieni la finestra ferma; guarda 63 bersagli per circa due minuti.")
                                    .multilineTextAlignment(.center)
                                Button("Acconsento: registra localmente") { controller.start() }
                                if controller.phase == .done { Button("Apri cartella sessione") { controller.reveal() } }
                            }
                        }.padding(35)
                    }
                }.overlay(alignment: .bottomTrailing) {
                    if controller.phase == .recording || controller.phase == .starting {
                        Button("Annulla (Esc)") { controller.cancel() }.keyboardShortcut(.cancelAction).padding()
                    }
                }
            }.frame(width: controller.boardWidth, height: controller.boardHeight)
                .onDisappear { controller.cancel() }
        }.windowResizability(.contentSize)
    }
}
