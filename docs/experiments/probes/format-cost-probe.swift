import AVFoundation
import Vision
import Foundation

// Compute-cost probe. Measures VisionLandmarks.observation() wall time per delivered frame under
// two *explicit* activeFormat selections. With no person in frame the detector returns nil, so
// this is NOT a latency-with-a-face measurement; it is the pixel-format cost floor. Nothing is stored.
final class Probe: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var times: [Double] = []; var ages: [Double] = []; var count = 0; var lock = NSLock()
    var refine: Bool = false
    func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let b = CMSampleBufferGetImageBuffer(s) else { return }
        let t0 = ProcessInfo.processInfo.systemUptime
        _ = VisionLandmarks.observation(in: b, time: 0, preferLargestFace: false)
        let dt = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        lock.lock(); times.append(dt); count += 1; lock.unlock()
    }
}
func run(_ w: Int32, _ h: Int32, frames: Int = 90) -> [Double] {
    guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) else { return [] }
    let s = AVCaptureSession(); s.beginConfiguration(); s.sessionPreset = .vga640x480
    guard let f = d.formats.first(where: { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width == w && CMVideoFormatDescriptionGetDimensions($0.formatDescription).height == h }) else { print("no format"); return [] }
    try? d.lockForConfiguration(); d.activeFormat = f
    if let r = f.videoSupportedFrameRateRanges.first(where: { $0.maxFrameRate >= 30 }) { d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30); d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30) }
    d.unlockForConfiguration()
    guard let i = try? AVCaptureDeviceInput(device: d), s.canAddInput(i) else { return [] }
    s.addInput(i)
    let out = AVCaptureVideoDataOutput(); out.alwaysDiscardsLateVideoFrames = true
    out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let p = Probe(); out.setSampleBufferDelegate(p, queue: DispatchQueue(label: "probe"))
    s.addOutput(out); s.commitConfiguration(); s.startRunning()
    Thread.sleep(forTimeInterval: 0.8) // warm-up, not recorded
    p.lock.lock(); p.times.removeAll(); p.count = 0; p.lock.unlock()
    Thread.sleep(forTimeInterval: Double(frames) / 30 + 1.0)
    s.stopRunning(); p.lock.lock(); let r = p.times; p.lock.unlock()
    return r
}
func stats(_ name: String, _ a: [Double]) { guard !a.isEmpty else { print(name, "no frames"); return }
    let s = a.sorted(); print(String(format: "%@: n=%d p50=%.1f ms p95=%.1f ms (format cost, no face present)", name, s.count, s[s.count/2], s[Int(Double(s.count)*0.95)])) }
stats("1920x1080", run(1920, 1080)); stats("1280x720", run(1280, 720)); stats("640x480", run(640, 480))
