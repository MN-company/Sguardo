import AVFoundation
import Foundation
// Device inventory only: formats, fps ranges, and what the preset actually selects. No frames
// are analysed, nothing is stored, no accuracy is claimed.
let status = AVCaptureDevice.authorizationStatus(for: .video)
print("camera auth:", status.rawValue)
guard let d = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) else { print("no camera"); exit(0) }
print("device:", d.localizedName, "type:", d.deviceType.rawValue)
var seen = Set<String>()
for f in d.formats {
    let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
    let rates = f.videoSupportedFrameRateRanges.map { String(format: "%.1f-%.1f", $0.minFrameRate, $0.maxFrameRate) }.joined(separator: ",")
    let key = "\(dims.width)x\(dims.height)"
    if seen.contains(key) { continue }; seen.insert(key)
    print(" format", key, "fps", rates)
}
for preset in [AVCaptureSession.Preset.hd1280x720, .vga640x480, .hd1920x1080, .hd4K3840x2160, .photo] {
    print("canSet", preset.rawValue, AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified).map { _ in "" } == nil ? "?" : "", d.supportsSessionPreset(preset))
}
// What format does a session pick under the hd1280x720 preset?
let s = AVCaptureSession(); s.beginConfiguration(); s.sessionPreset = .hd1280x720
if let i = try? AVCaptureDeviceInput(device: d), s.canAddInput(i) { s.addInput(i) }
s.commitConfiguration()
print("preset hd1280x720 -> activeFormat", CMVideoFormatDescriptionGetDimensions(d.activeFormat.formatDescription))
// Can we pin 30 fps explicitly at 720p?
for f in d.formats where CMVideoFormatDescriptionGetDimensions(f.formatDescription).width == 1280 {
    print(" 720p format", CMVideoFormatDescriptionGetDimensions(f.formatDescription), "ranges", f.videoSupportedFrameRateRanges.map { "\($0.minFrameRate)-\($0.maxFrameRate)" })
}
