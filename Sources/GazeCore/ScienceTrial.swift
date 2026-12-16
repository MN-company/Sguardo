import Foundation

/// Controlled, non-writing benchmark. All three decoders see the same mapped gaze,
/// filter, geometry, fixed dwell and instructed target. It never calls an app action.
/// The labels are stimulus instructions, not independently measured human intent.
public struct ScienceTrial {
    public enum Stage: Equatable, Sendable {
        case introduction, reading, release, target(Int), finished
        public var duration: Double {
            switch self {
            case .introduction: return 5
            case .reading: return 8
            case .release: return 1
            case .target: return 2.4
            case .finished: return 0
            }
        }
        public var target: Int? { if case .target(let key) = self { return key }; return nil }
    }
    public struct Metrics: Codable, Sendable {
        public var correctTrials = 0
        public var wrongTrials = 0
        public var missedTrials = 0
        public var extraActivations = 0
        public var readingActivations = 0
        public var releaseActivations = 0
        public var earlyActivations = 0
        public var medianLatencyMS: Double?
        public var regionCorrect: [Int]
        public var regionTotal: [Int]
        fileprivate init(count: Int) {
            regionCorrect = Array(repeating: 0, count: count)
            regionTotal = Array(repeating: 0, count: count)
        }
    }
    public struct Residuals: Codable, Sendable {
        public let fixations: Int
        public let biasX: Double, biasY: Double
        public let varianceX: Double, varianceY: Double, covarianceXY: Double
        public let centroidRMSE: Double
    }
    public struct Report: Codable, Sendable {
        public let schema = 1
        public let protocolVersion = "fixed-board-v1"
        public let keyCount: Int
        public let dwellSeconds: Double
        public let targetTrials: Int
        public let readingSeconds: Double
        public let releaseSeconds: Double
        public let totalSeconds: Double
        public let deliveredFrames: Int
        public let validFrames: Int
        public let validTimeFraction: Double
        public let minimumStageCoverage: Double
        public let maxMassBelowThresholdFraction: Double?
        public let baseline: Metrics
        public let previous: Metrics
        public let science: Metrics
        public let fixationResiduals: Residuals?
        public let sufficientCoverage: Bool
    }
    private struct ResultAccumulator {
        var metrics: Metrics
        var hits: [(key: Int, elapsed: Double)] = []
        var latencies: [Double] = []
        init(count: Int) { metrics = Metrics(count: count) }
        mutating func finish(_ stage: Stage) {
            switch stage {
            case .reading: metrics.readingActivations += hits.count
            case .release: metrics.releaseActivations += hits.count
            case .target(let key):
                metrics.regionTotal[key] += 1
                let early = hits.filter { $0.elapsed < 0.30 }.count
                metrics.earlyActivations += early
                let correct = hits.filter { $0.key == key && $0.elapsed >= 0.30 }
                if hits.contains(where: { $0.key != key }) || early > 0 {
                    metrics.wrongTrials += 1
                } else if let first = correct.first {
                    metrics.correctTrials += 1; metrics.regionCorrect[key] += 1
                    latencies.append(first.elapsed*1000)
                } else {
                    metrics.missedTrials += 1
                }
                metrics.extraActivations += max(0, hits.count - 1)
            default: break
            }
            hits.removeAll(keepingCapacity: true)
        }
        func report() -> Metrics {
            var result = metrics
            let a = latencies.sorted()
            if !a.isEmpty { result.medianLatencyMS = a.count % 2 == 0 ? (a[a.count/2-1]+a[a.count/2])/2 : a[a.count/2] }
            return result
        }
    }
    public let keyCount: Int
    public let dwellSeconds = 0.85
    public let regions: [Region]
    private let stages: [Stage]
    private var index = 0
    public private(set) var onset: Double
    public var stage: Stage { stages[index] }
    private var dwell = Dwell()
    private var previous = StreamingKeyDecoder()
    private var science = StreamingKeyDecoder(mode: .timeWeighted)
    private var a: ResultAccumulator, b: ResultAccumulator, c: ResultAccumulator
    private var filter = AdaptiveFilter()
    private var lastFrame: Double?
    private var lastValid: Double?
    private var delivered = 0, valid = 0, feasibleFrames = 0, impossibleFrames = 0
    private var totalSeconds = 0.0, validSeconds = 0.0, readingSeconds = 0.0, releaseSeconds = 0.0
    private var fixationPoints: [Point] = [], residuals: [Point] = []
    private var targetsSeen = 0
    private var stageValidSeconds = 0.0
    private var minimumStageCoverage = 1.0
    public init(compact: Bool, start: Double) {
        keyCount = compact ? 9 : 4
        regions = compact ? CalibrationQuality.compactRegions : CalibrationQuality.spaciousRegions
        var sequence: [Stage] = [.introduction, .reading]
        // Each key twice; second pass reverses the order, including a repeated endpoint.
        let order = Array(0..<keyCount) + Array((0..<keyCount).reversed())
        for key in order { sequence += [.release, .target(key)] }
        stages = sequence + [.release, .reading, .finished]
        onset = start
        a = .init(count: keyCount); b = .init(count: keyCount); c = .init(count: keyCount)
    }
    public func fraction(now: Double) -> Double {
        guard stage.duration > 0 else { return 1 }
        return max(0, min(1, (now-onset)/stage.duration))
    }
    /// Advance on the host clock even if the camera stalls. Each onset is the actual
    /// software update time, not an ideal FPS-derived timestamp (not photon onset).
    public mutating func advance(now: Double) {
        guard now.isFinite, stage != .finished, now-onset >= stage.duration else { return }
        let elapsed = now-onset
        if stage != .introduction {
            totalSeconds += elapsed
            minimumStageCoverage = min(minimumStageCoverage, stageValidSeconds/elapsed)
        }
        stageValidSeconds = 0
        if stage == .reading { readingSeconds += elapsed }
        if stage == .release { releaseSeconds += elapsed }
        if let key = stage.target {
            targetsSeen += 1
            if fixationPoints.count >= 12 {
                let xs = fixationPoints.map(\.x).sorted(), ys = fixationPoints.map(\.y).sorted()
                let region = regions[key]
                residuals.append(Point(xs[xs.count/2]-(region.x+region.w/2),
                                       ys[ys.count/2]-(region.y+region.h/2)))
            }
        }
        fixationPoints.removeAll(keepingCapacity: true)
        a.finish(stage); b.finish(stage); c.finish(stage)
        index += 1; onset = now
        // No decoder reset on target transitions. Only the denominator's time
        // integration restarts at onset; never credit unobserved inter-stage time.
        lastValid = nil
    }
    public mutating func observe(time: Double, point: Point?, calibrationError: Double) {
        guard stage != .finished, time.isFinite, time >= onset,
              lastFrame.map({ time > $0 }) ?? true else { return }
        let gap = lastFrame.map { time-$0 } ?? .infinity
        lastFrame = time
        let measured = stage != .introduction
        if measured { delivered += 1 }
        guard let point, point.x.isFinite, point.y.isFinite, abs(point.x) <= 4, abs(point.y) <= 4,
              calibrationError.isFinite,
              calibrationError >= 0 else {
            lastValid = nil
            dwell.cancelCandidate()
            _ = dwell.update("uncertain", time: time, duration: dwellSeconds, released: false, neutral: false)
            previous.noteMissing(time: time); science.noteMissing(time: time)
            return
        }
        if measured {
            valid += 1
            if let lastValid, time-lastValid <= 0.15 {
                validSeconds += time-lastValid; stageValidSeconds += time-lastValid
            }
        }
        lastValid = time
        if gap > 0.15 { filter.reset(); dwell.reset() }
        let smooth = filter.update(point, time: time)
        let sigma = CalibrationQuality.uncertainty(error: calibrationError, jitter: max(0.006,filter.residualSpread))
        let stable = filter.isStationary || filter.currentSpeed < 0.45
        let neutral = CalibrationQuality.isNeutral(point)
        let inside = (0...1).contains(point.x) && (0...1).contains(point.y)
        let evidence = CalibrationQuality.selectionEvidence(smooth, regions: regions, sigma: sigma)
        let mass = evidence.masses
        let n = Region("neutral", 0, 0, 1, 0.36).mass(smooth, sigma: sigma)
        // An observed saccade cancels dwell but is not a camera outage.
        // Assign all mass to outside, never credit neutral during motion.
        let moving = Array(repeating: 0.0, count: keyCount + 1) + [1.0]
        let scores: [Double]? = !inside ? nil : stable ? mass+[n,max(0,1-mass.reduce(0,+)-n)] : moving
        let key = inside && stable && mass[evidence.best] > 0.38 && evidence.margin > 0.10 ? String(evidence.best) : "uncertain"
        // This is the original Dwell core under the same fixed neutral-release protocol,
        // not a reconstruction of magnetic snap, language models or page navigation.
        let legacyHit = dwell.update(neutral ? nil : key, time: time, duration: dwellSeconds,
                                     released: neutral && stable, neutral: neutral && stable)
        let previousHit = previous.update(time: time, layout: 1, keyCount: keyCount, scores: scores,
                                          anchorValid: true, released: false, neutral: neutral && stable, dwell: dwellSeconds)
        let scienceHit = science.update(time: time, layout: 1, keyCount: keyCount, scores: scores,
                                        anchorValid: true, released: false, neutral: neutral && stable, dwell: dwellSeconds)
        let elapsed = time-onset
        if measured {
            if let legacyHit, let key = Int(legacyHit) { a.hits.append((key,elapsed)) }
            if let previousHit { b.hits.append((previousHit,elapsed)) }
            if let scienceHit { c.hits.append((scienceHit,elapsed)) }
        }
        if let target = stage.target, elapsed >= 0.5 {
            fixationPoints.append(point)
            if stable && inside {
                feasibleFrames += 1
                let r = regions[target]
                let center = Point(r.x+r.w/2,r.y+r.h/2)
                if r.mass(center,sigma:sigma) < 0.75 { impossibleFrames += 1 }
            }
        }
    }
    public func report() -> Report? {
        guard stage == .finished, totalSeconds > 0 else { return nil }
        let coverage = min(1,validSeconds/totalSeconds)
        var covariance: Residuals?
        if residuals.count >= 2 {
            let n = Double(residuals.count)
            let x = residuals.map(\.x).reduce(0,+)/n, y = residuals.map(\.y).reduce(0,+)/n
            covariance = Residuals(fixations: residuals.count, biasX: x, biasY: y,
                varianceX: residuals.reduce(0.0){$0+pow($1.x-x,2)}/(n-1),
                varianceY: residuals.reduce(0.0){$0+pow($1.y-y,2)}/(n-1),
                covarianceXY: residuals.reduce(0.0){$0+($1.x-x)*($1.y-y)}/(n-1),
                centroidRMSE: sqrt(residuals.reduce(0.0){$0+$1.x*$1.x+$1.y*$1.y}/n))
        }
        return Report(keyCount: keyCount, dwellSeconds: dwellSeconds, targetTrials: targetsSeen,
            readingSeconds: readingSeconds, releaseSeconds: releaseSeconds, totalSeconds: totalSeconds,
            deliveredFrames: delivered, validFrames: valid, validTimeFraction: coverage,
            minimumStageCoverage: minimumStageCoverage,
            maxMassBelowThresholdFraction: feasibleFrames > 0 ? Double(impossibleFrames)/Double(feasibleFrames) : nil,
            baseline: a.report(), previous: b.report(), science: c.report(), fixationResiduals: covariance,
            sufficientCoverage: coverage >= 0.8 && minimumStageCoverage >= 0.75 && residuals.count == targetsSeen)
    }
}
