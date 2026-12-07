import Foundation

/// In-memory counts over a recent window. No images, landmarks or text.
public struct TrackingDiagnostics {
    public enum Result: Equatable { case missingLandmarks, rejectedPose, late, accepted }
    private struct Frame {
        let time: Double
        let processingDelay: Double
        let result: Result
    }

    private var frames: [Frame] = []
    public init() {}

    public mutating func record(time: Double, processingDelay: Double, result: Result) {
        frames.append(Frame(time: time, processingDelay: processingDelay, result: result))
        if frames.count > 240 { frames.removeFirst(frames.count - 240) }
    }

    public struct Snapshot {
        public let framesPerSecond: Double
        public let usableFraction: Double
        public let rejectedPose: Int
        public let late: Int
        public let medianDelayMilliseconds: Double
        public let p95DelayMilliseconds: Double
    }

    public func snapshot(now: Double) -> Snapshot? {
        let recent = frames.filter { $0.time >= now - 3 && $0.time <= now }
        guard let first = recent.first, let last = recent.last,
              recent.count >= 2, now - last.time < 0.6,
              last.time - first.time > 0 else { return nil }

        let delays = recent.map(\.processingDelay).sorted()
        let middle = delays.count / 2
        let median = delays.count.isMultiple(of: 2)
            ? (delays[middle - 1] + delays[middle]) / 2
            : delays[middle]

        return Snapshot(
            framesPerSecond: Double(recent.count - 1) / (last.time - first.time),
            usableFraction: Double(recent.filter { $0.result == .accepted }.count) / Double(recent.count),
            rejectedPose: recent.filter { $0.result == .rejectedPose }.count,
            late: recent.filter { $0.result == .late }.count,
            medianDelayMilliseconds: median * 1_000,
            p95DelayMilliseconds: delays[Int(ceil(0.95 * Double(delays.count))) - 1] * 1_000
        )
    }
}
