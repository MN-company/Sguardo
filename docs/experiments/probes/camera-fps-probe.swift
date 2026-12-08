import AVFoundation
import Foundation
// Device-fact probe (face-independent): delivered frame rate and buffer dimensions under
// (a) the .hd1280x720 preset the app uses and (b) an explicit 1280x720 activeFormat.
// No frames are analysed or stored.
final class Counter: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    var count = 0; var dims = ""; var lock = NSLock()
    func captureOutput(_ o: AVCaptureOutput, didOutput s: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let b = CMSampleBufferGetImageBuffer(s) else { return }
        lock.lock()
        count += 1
        dims = "\(CVPixelBufferGetWidth(b))x\(CVPixelBufferGetHeight(b))"
        lock.unlock()
    }
}
func run(_ label: String, explicit: Bool, seconds: Double) {
    guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) else { return }
    let s = AVCaptureSession(); s.beginConfiguration()
    s.sessionPreset = .hd1280x720
    guard let i = try? AVCaptureDeviceInput(device: d), s.canAddInput(i) else { print(label, "no input"); return }
    s.addInput(i)
    // (format pin moved after startRunning, see below)
    let out = AVCaptureVideoDataOutput(); out.alwaysDiscardsLateVideoFrames = true
    out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    let c = Counter(); out.setSampleBufferDelegate(c, queue: DispatchQueue(label: "probe"))
    s.addOutput(out); s.commitConfiguration(); s.startRunning()
    if explicit {
        do { try d.lockForConfiguration() } catch { print(label, "lock failed", error); return }
        guard let hd = d.formats.first(where: { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width == 1280 && CMVideoFormatDescriptionGetDimensions($0.formatDescription).height == 720 }) else { print(label, "no 720p format"); return }
        d.activeFormat = hd
        d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
        d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
        d.unlockForConfiguration()
        let readback = CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription)
        print(label, "activeFormat after set: \(readback.width)x\(readback.height)")
    }
    Thread.sleep(forTimeInterval: 1.0)
    c.lock.lock(); c.count = 0; c.lock.unlock()
    Thread.sleep(forTimeInterval: seconds)
    s.stopRunning()
    c.lock.lock(); let n = c.count, dims = c.dims; c.lock.unlock()
    print(String(format: "%@: delivered %d frames in %.0f s = %.1f fps, buffer %@",
                 label, n, seconds, Double(n) / seconds, dims))
}
run("preset .hd1280x720 (as shipped)", explicit: false, seconds: 6)
run("explicit 1280x720 format", explicit: true, seconds: 6)
