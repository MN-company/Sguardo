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


/// Time-aware experimental decoder. Separate from the production dwell path.
/// Short dropouts pause the clock; ambiguity and long gaps clear evidence.
/// The caller must invalidate the anchor using independent verified geometry.
public struct BoundedBayesianKeyDecoder: Sendable {
    public typealias Region = ExperimentalKeyDecoder.Region
    private var posterior = Array(repeating: 1.0 / 6, count: 6)
    private var last: Double?
    private var lastValid: Double?
    private var candidate: Region?
    private var elapsed = 0.0
    private var neutralElapsed = 0.0
    private var wasNeutral = false
    private var previousValid = false
    private var latched: Bool
    private let dwell: Double
    private let maxGap: Double

    public init(dwell: Double = 0.58, maxGap: Double = 0.15, requireRelease: Bool = true) {
        self.dwell = dwell.isFinite ? max(0.35, dwell) : 0.58
        self.maxGap = maxGap.isFinite ? min(0.2, max(0.04, maxGap)) : 0.15
        self.latched = requireRelease
    }

    private static func normalized(_ scores: [Double]) -> [Double]? {
        guard scores.count == 6, scores.allSatisfy({ $0.isFinite && $0 >= 0 }),
              let largest = scores.max(), largest > 0 else { return nil }
        let scaled = scores.map { $0 / largest }
        let sum = scaled.reduce(0, +)
        return scaled.map { $0 / sum }
    }

    public static func adaptiveMixture(_ inputs: [(scores: [Double], reliability: Double)]) -> [Double]? {
        let votes = inputs.compactMap { input -> (p: [Double], weight: Double, region: Region)? in
            guard input.reliability.isFinite, input.reliability > 0,
                  let p = normalized(input.scores),
                  let region = ExperimentalKeyDecoder.choice(p) else { return nil }
            let ordered = p.sorted(by: >)
            return (p, input.reliability * (ordered[0] - ordered[1]), region)
        }
        guard votes.count >= 2, votes.allSatisfy({ $0.region == votes[0].region }),
              let largest = votes.map({ $0.weight }).max(), largest > 0 else { return nil }
        var result = Array(repeating: 0.0, count: 6), mass = 0.0
        for vote in votes {
            let w = vote.weight / largest
            mass += w
            for i in result.indices { result[i] += vote.p[i] * w }
        }
        return result.map { $0 / mass }
    }

    private mutating func clearCandidate() {
        posterior = Array(repeating: 1.0 / 6, count: 6)
        candidate = nil; elapsed = 0
    }

    public mutating func reset(requireRelease: Bool = true) {
        clearCandidate()
        last = nil; lastValid = nil; neutralElapsed = 0
        wasNeutral = false; previousValid = false; latched = requireRelease
    }

    public mutating func update(time: Double, scores: [Double]?, anchorValid: Bool = true) -> Region? {
        guard anchorValid else { reset(); return nil }
        guard time.isFinite, last.map({ time > $0 }) ?? true else { return nil }
        var dt = last.map { time - $0 } ?? 0
        last = time
        if dt > maxGap {
            let preserveLatch = latched
            reset(requireRelease: preserveLatch)
            last = time; dt = 0
        }
        guard let scores, let p = Self.normalized(scores) else {
            previousValid = false; neutralElapsed = 0; wasNeutral = false
            if lastValid.map({ time - $0 > maxGap }) ?? true { clearCandidate() }
            return nil
        }
        if let lastValid, time - lastValid > maxGap { clearCandidate() }
        let persistence = dt > 0 ? exp(-dt / 0.12) : 0.7
        let unnormalized = zip(posterior, p).map { pair in
            (persistence * pair.0 + (1 - persistence) / 6) * pow(max(pair.1, 1e-8), 0.75)
        }
        guard let next = Self.normalized(unnormalized) else { clearCandidate(); return nil }
        posterior = next
        let current = ExperimentalKeyDecoder.choice(p)
        let accumulated = ExperimentalKeyDecoder.choice(posterior)
        let credit = previousValid ? dt : 0
        previousValid = true; lastValid = time
        if current == .neutral && accumulated == .neutral {
            neutralElapsed += wasNeutral ? credit : 0
            wasNeutral = true
            if neutralElapsed >= 0.14 { latched = false }
        } else { neutralElapsed = 0; wasNeutral = false }
        let key = current == accumulated && current?.isKey == true ? current : nil
        elapsed = key != nil && key == candidate ? elapsed + credit : 0
        candidate = key
        guard let key, !latched, elapsed >= dwell else { return nil }
        latched = true
        return key
    }
}
