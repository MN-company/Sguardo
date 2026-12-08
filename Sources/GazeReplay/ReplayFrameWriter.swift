import Foundation

/// Numeric-only local output. Includes missing observations, so paired comparisons cannot
/// accidentally discard the frames where one tracker fails. Not anonymous biometric data.
struct ReplayFrame: Codable {
    let frame: Int
    let time: Double
    let fixation: Int
    let phase: String
    let x: Double
    let y: Double
    let processingMS: Double
    let features: [Double]?
    let quality: Double?
    let poseMeasured: Bool?
}
final class ReplayFrameWriter {
    private let handle: FileHandle
    private let encoder = JSONEncoder()
    init(url: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: url.path), manager.createFile(atPath: url.path, contents: nil,
            attributes: [.posixPermissions: 0o600]) else {
            throw NSError(domain: "gaze-replay", code: 2, userInfo: [NSLocalizedDescriptionKey: "Refusing to overwrite replay output"])
        }
        handle = try FileHandle(forWritingTo: url)
    }
    func append(_ frame: ReplayFrame) throws {
        let finite = frame.features?.allSatisfy(\.isFinite) ?? false
        let row = ReplayFrame(frame: frame.frame, time: frame.time, fixation: frame.fixation,
            phase: frame.phase, x: frame.x, y: frame.y, processingMS: frame.processingMS,
            features: finite ? frame.features : nil,
            quality: finite && (frame.quality?.isFinite ?? false) ? frame.quality : nil,
            poseMeasured: finite ? frame.poseMeasured : nil)
        var data = try encoder.encode(row); data.append(10); try handle.write(contentsOf: data)
    }
    func close() throws { try handle.close() }
}
