import Foundation

/// Layout-independent experimental temporal decoder. Outputs are observations, not actions.
/// State changes require independently verified geometry, and short gaps earn no dwell.
public struct StreamingKeyDecoder: Sendable {
    public struct Expert: Sendable {
        public let family: String
        public let scores: [Double]
        public let reliability: Double
        public let quality: Double
        public init(family: String, scores: [Double], reliability: Double, quality: Double) {
            self.family = family; self.scores = scores
            self.reliability = reliability; self.quality = quality
        }
    }

    public enum EvidenceMode: Sendable { case legacy, timeWeighted }
    private let mode: EvidenceMode
    private var requiresNeutral = true
    private var previousRelease = false
    public var accumulatedScores: [Double] { posterior }
    private var layout: UInt64?
    private var count = 0
    private var posterior: [Double] = []
    private var last: Double?
    private var lastValid: Double?
    private var previousValid = false
    private var candidate: Int?
    private var elapsed = 0.0
    private var neutralElapsed = 0.0
    private var previousNeutral = false
    public private(set) var latched = true
    public private(set) var progress = 0.0
    public init(mode: EvidenceMode = .legacy) { self.mode = mode }

    public static func normalize(_ scores: [Double], count: Int) -> [Double]? {
        guard count >= 4, count <= 34, scores.count == count,
              scores.allSatisfy({ $0.isFinite && $0 >= 0 }),
              let maximum = scores.max(), maximum > 0 else { return nil }
        let scaled = scores.map { $0 / maximum }
        let sum = scaled.reduce(0, +)
        guard sum.isFinite, sum > 0 else { return nil }
        return scaled.map { $0 / sum }
    }

    public static func choice(_ scores: [Double]) -> Int? {
        guard let p = normalize(scores, count: scores.count) else { return nil }
        let sorted = p.indices.sorted { p[$0] > p[$1] }
        let best = sorted[0]
        return p[best] >= 0.75 && p[best] - p[sorted[1]] >= 0.25 ? best : nil
    }

    /// One vote per independent tracker family. Representatives are picked on external
    /// reliability, not on whichever sibling happens to be most confident this frame.
    /// Two confident families required; any confident disagreement vetoes.
    public static func fuse(_ inputs: [Expert], keyCount: Int) -> [Double]? {
        guard (2...32).contains(keyCount) else { return nil }
        var families: [String: (p: [Double], weight: Double)] = [:]
        for input in inputs {
            guard !input.family.isEmpty, input.reliability.isFinite,
                  (0...1).contains(input.reliability), input.reliability > 0,
                  input.quality.isFinite, (0...1).contains(input.quality), input.quality > 0,
                  let p = normalize(input.scores, count: keyCount + 2) else { continue }
            let weight = input.reliability * input.quality
            if let old = families[input.family] {
                if old.weight > weight { continue }
                if old.weight == weight {
                    // Equal-ranked siblings with different distributions are ambiguous.
                    if old.p != p { return nil }
                    continue
                }
            }
            families[input.family] = (p, weight)
        }
        let votes = families.keys.sorted().compactMap { family -> (p: [Double], w: Double, key: Int)? in
            guard let item = families[family], let key = choice(item.p) else { return nil }
            let sorted = item.p.sorted(by: >)
            return (item.p, item.weight * (sorted[0] - sorted[1]), key)
        }
        guard votes.count >= 2, votes.allSatisfy({ $0.key == votes[0].key }),
              let maximum = votes.map(\.w).max(), maximum > 0 else { return nil }
        var sum = Array(repeating: 0.0, count: keyCount + 2)
        var total = 0.0
        for vote in votes {
            let weight = vote.w / maximum
            total += weight
            for i in sum.indices { sum[i] += vote.p[i] * weight }
        }
        return sum.map { $0 / total }
    }

    private mutating func clearEvidence() {
        posterior = count > 0 ? Array(repeating: 1.0 / Double(count), count: count) : []
        candidate = nil; elapsed = 0; neutralElapsed = 0
        previousNeutral = false; previousValid = false; progress = 0
    }

    public mutating func invalidate() { self = Self(mode: mode) }

    public mutating func noteMissing(time: Double) {
        guard time.isFinite, last.map({ time > $0 }) ?? true else { return }
        last = time; previousValid = false; neutralElapsed = 0; previousNeutral = false
        if lastValid.map({ time - $0 > 0.15 }) ?? true {
            clearEvidence(); latched = true
            requiresNeutral = true; previousRelease = true
        }
    }

    /// A valid but moving observation is neither a fixation nor a tracking dropout.
    /// Cancel dwell and evidence without undoing a verified release. Missing samples
    /// and discontinuities still force a fresh neutral witness.
    public mutating func noteMovement(time: Double) {
        guard time.isFinite, last.map({ time > $0 }) ?? true else { return }
        if lastValid.map({ time - $0 > 0.15 }) ?? true {
            latched = true; requiresNeutral = true; previousRelease = true
        }
        clearEvidence()
        last = time; lastValid = time
    }

    /// scores: keyCount key masses, then neutral and outside. The release boolean is
    /// a geometric witness supplied by the caller, never inferred from classifier scores.
    public mutating func update(time: Double, layout generation: UInt64, keyCount: Int,
                                scores: [Double]?, anchorValid: Bool, released: Bool,
                                neutral: Bool, dwell: Double = 0.58) -> Int? {
        guard anchorValid, (2...32).contains(keyCount), dwell.isFinite, dwell >= 0.35 else {
            invalidate(); return nil
        }
        guard time.isFinite, last.map({ time > $0 }) ?? true else { return nil }
        if layout != generation || count != keyCount + 2 {
            count = keyCount + 2; layout = generation
            clearEvidence(); latched = true; last = nil; lastValid = nil
            requiresNeutral = true; previousRelease = true
        }
        let dt = last.map { time - $0 } ?? 0
        guard let scores, let p = Self.normalize(scores, count: count) else {
            noteMissing(time: time); return nil
        }
        if dt > 0.15 || (lastValid.map { time - $0 > 0.15 } ?? false) {
            clearEvidence(); latched = true
            requiresNeutral = true; previousRelease = true
        }
        last = time
        let credit = previousValid && dt <= 0.15 ? dt : 0
        let freshRelease = (lastValid.map { time - $0 <= 0.15 } ?? false) && !previousRelease && released
        let next: [Double]
        switch mode {
        case .legacy:
            let persistence = credit > 0 ? exp(-credit / 0.12) : 0.7
            next = zip(posterior, p).map { pair in
                (persistence * pair.0 + (1 - persistence) / Double(count)) * pow(max(pair.1, 1e-8), 0.75)
            }
        case .timeWeighted:
            // Exact exponential integration for constant piecewise evidence. Unlike
            // multiplying frame likelihoods, it cannot manufacture confidence by FPS.
            // These are smoothed geometric scores, NOT calibrated intent posteriors.
            let weight = -expm1(-credit / 0.12)
            next = zip(posterior, p).map { (1-weight)*$0.0 + weight*$0.1 }
        }
        guard let normalized = Self.normalize(next, count: count) else { invalidate(); return nil }
        posterior = normalized
        previousValid = true; lastValid = time
        let current = Self.choice(p), accumulated = Self.choice(posterior)
        if neutral && current == keyCount && accumulated == keyCount {
            neutralElapsed += previousNeutral ? credit : 0
            previousNeutral = true
            if neutralElapsed >= 0.14 { latched = false; requiresNeutral = false }
        } else {
            neutralElapsed = 0; previousNeutral = false
        }
        if mode == .legacy {
            if released { latched = false }
        } else if freshRelease && !requiresNeutral {
            latched = false
        }
        previousRelease = released
        let key = current.flatMap { $0 < keyCount && $0 == accumulated && !neutral ? $0 : nil }
        if latched || key == nil {
            candidate = nil; elapsed = 0; progress = 0; return nil
        }
        elapsed = key == candidate ? elapsed + credit : 0
        candidate = key; progress = min(1, elapsed / dwell)
        guard let key, elapsed >= dwell else { return nil }
        latched = true; candidate = nil; elapsed = 0; progress = 0
        return key
    }
}
