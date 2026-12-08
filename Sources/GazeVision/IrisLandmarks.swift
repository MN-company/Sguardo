import CMediaPipe
import CoreVideo
import Foundation
import GazeCore

/// Native experimental tracker. Requires a local, pinned MediaPipe runtime.
public final class IrisLandmarks {
    public enum Failure: LocalizedError {
        case startup(String), frame
        public var errorDescription: String? {
            switch self {
            case .startup(let message): return message
            case .frame: return "MediaPipe could not process the frame."
            }
        }
    }

    private let handle: OpaquePointer
    private var lastTimestamp: Int64 = -1

    public init(runtimeDirectory: URL) throws {
        let dylib = runtimeDirectory.appendingPathComponent("libmediapipe.dylib").path
        let model = runtimeDirectory.appendingPathComponent("face_landmarker.task").path
        var message = [CChar](repeating: 0, count: 512)
        guard let handle = sg_iris_create(dylib, model, &message, message.count) else {
            throw Failure.startup(String(cString: message))
        }
        self.handle = handle
    }

    deinit { sg_iris_close(handle) }

    public func observation(in buffer: CVPixelBuffer, time: Double) throws -> Observation? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              time.isFinite, time >= 0, time < Double(Int64.max / 1_000),
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw Failure.frame
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(buffer) else { throw Failure.frame }
        let timestamp = max(lastTimestamp + 1, Int64((time * 1_000).rounded()))
        lastTimestamp = timestamp
        // Twelve columns, same contract as FeatureLayout.count.
        var vector = [Double](repeating: 0, count: FeatureLayout.count)
        let result = sg_iris_measure(handle, data.assumingMemoryBound(to: UInt8.self),
                                     CVPixelBufferGetBytesPerRow(buffer),
                                     Int32(CVPixelBufferGetWidth(buffer)), Int32(CVPixelBufferGetHeight(buffer)),
                                     timestamp, &vector)
        guard result >= 0 else { throw Failure.frame }
        // C returns success only when it extracted a finite facial transform and pose.
        // quality=1 is a legacy validity sentinel, NOT a calibrated confidence score.
        return result == 1 ? Observation(vector, time: time, quality: 1, poseAvailable: true) : nil
    }
}
