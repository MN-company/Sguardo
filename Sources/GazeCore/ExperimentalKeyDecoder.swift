import Foundation

/// EXP-005: research only. Scores are not calibrated probabilities. Fixed four-key board.
/// The application must keep its validated dwell path until real-session confirmation.
public struct ExperimentalKeyDecoder: Sendable {
    public enum Region: Int, CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight, neutral, outside
        public var isKey: Bool { rawValue < 4 }
    }
    private var evidence = Array(repeating: 1.0 / 6, count: 6)
    private var lastTime: Double?
    private var candidate: Region?
    private var elapsed = 0.0
    private var neutralElapsed = 0.0
    private var wasNeutral = false
    private var latched: Bool
    private let dwell: Double
    private let maxGap: Double
    public init(dwell: Double = 0.58, maxGap: Double = 0.15, requireRelease: Bool = true) {
        self.dwell = dwell.isFinite ? max(0.35, dwell) : 0.58
        self.maxGap = maxGap.isFinite ? min(0.2, max(0.04, maxGap)) : 0.15
        self.latched = requireRelease
    }
    private static func normalized(_ p: [Double]) -> [Double]? {
        guard p.count == 6, p.allSatisfy({ $0.isFinite && $0 >= 0 }),
              let maxValue = p.max(), maxValue > 0 else { return nil }
        let scaled = p.map { $0 / maxValue }
        let sum = scaled.reduce(0, +)
        return scaled.map { $0 / sum }
    }
    public static func choice(_ scores: [Double]) -> Region? {
        guard let p = normalized(scores) else { return nil }
        let ordered = p.indices.sorted { p[$0] > p[$1] }
        guard p[ordered[0]] >= 0.75, p[ordered[0]] - p[ordered[1]] >= 0.25 else { return nil }
        return Region(rawValue: ordered[0])
    }
    /// A disagreement or a missing second expert is an abstention, not a vote.
    public static func agreement(_ inputs: [(scores: [Double], weight: Double)]) -> [Double]? {
        let valid = inputs.compactMap { input -> (p: [Double], w: Double)? in
            guard input.weight.isFinite, input.weight > 0, let p = normalized(input.scores) else { return nil }
            return (p, input.weight)
        }
        guard valid.count >= 2, let first = choice(valid[0].p),
              valid.allSatisfy({ choice($0.p) == first }), let wMax = valid.map(\.w).max() else { return nil }
        var total = 0.0, sum = Array(repeating: 0.0, count: 6)
        for (p, weight) in valid {
            let w = weight / wMax
            total += w
            for i in p.indices { sum[i] += w * p[i] }
        }
        return sum.map { $0 / total }
    }
    private mutating func clearEvidence() {
        evidence = Array(repeating: 1.0 / 6, count: 6)
        candidate = nil; elapsed = 0; neutralElapsed = 0; wasNeutral = false
    }
    public mutating func reset(requireRelease: Bool = true) {
        clearEvidence(); lastTime = nil; latched = requireRelease
    }
    /// Time must be the monotonic capture timestamp. Missing frames never earn dwell credit.
    public mutating func update(time: Double, scores: [Double]?) -> Region? {
        guard time.isFinite, lastTime.map({ time > $0 }) ?? true else { return nil }
        let dt = lastTime.map { time - $0 } ?? 0
        lastTime = time
        guard dt <= maxGap, let scores, let p = Self.normalized(scores) else {
            clearEvidence(); return nil
        }
        let next = zip(evidence, p).map { (0.7 * $0.0 + 0.3 / 6) * max($0.1, 1e-8) }
        guard let normalized = Self.normalized(next) else { clearEvidence(); return nil }
        evidence = normalized
        let current = Self.choice(p), accumulated = Self.choice(evidence)
        if current == .neutral && accumulated == .neutral {
            neutralElapsed += wasNeutral ? dt : 0
            wasNeutral = true
            if neutralElapsed >= 0.14 { latched = false }
        } else { neutralElapsed = 0; wasNeutral = false }
        let key = current == accumulated && current?.isKey == true ? current : nil
        elapsed = key != nil && key == candidate ? elapsed + dt : 0
        candidate = key
        guard let key, !latched, elapsed >= dwell else { return nil }
        latched = true
        return key
    }
}
