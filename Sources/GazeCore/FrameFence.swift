import Foundation

/// Rejects camera observations captured before the current UI/flow generation.
/// Compare timestamps on the same monotonic host clock, never wall-clock time.
public struct FrameFence: Sendable {
    public private(set) var generation: UInt64 = 0
    private var notBefore = -Double.infinity
    public init() {}
    public mutating func advance(at time: Double) {
        guard time.isFinite, time >= notBefore else { return }
        notBefore = time; generation &+= 1
    }
    public func accepts(captureTime: Double) -> Bool {
        captureTime.isFinite && captureTime >= notBefore
    }
}
