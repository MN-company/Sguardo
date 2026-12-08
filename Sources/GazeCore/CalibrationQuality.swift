import Foundation

/// Errors use normalized board coordinates, without assumptions about screen
/// size or viewing distance. Fixation precision and target accuracy are separate.
public struct CalibrationQuality {
    public enum Layout: Equatable { case compact, spacious, unavailable }

    /// Verification targets, kept at the four corners plus the neutral strip. They are
    /// deliberately *different* from the calibration grid: measuring on the points you fitted
    /// hides overfitting.
    public static let targets = [
        Point(0.175, 0.47), Point(0.825, 0.47),
        Point(0.175, 0.87), Point(0.825, 0.87),
        Point(0.50, 0.23)
    ]

    /// Model-selection fixations, distinct from both the fit lattice and final verification.
    public static let residualSelectionTargets = [
        Point(0.25, 0.43), Point(0.75, 0.43),
        Point(0.25, 0.79), Point(0.75, 0.79), Point(0.56, 0.25)
    ]

    /// Calibration grid: a 7x7 lattice plus the neutral strip centre = 50 points, sampled at
    /// 0.6 s each for 30 usable samples.
    ///
    /// Why so many, with numbers. The three error floors are: point spacing (~h^2 of the
    /// model), per-frame noise over sqrt(N samples), and about one degree of physiological
    /// drift during a fixation, which is 0.026 of the screen and cannot be calibrated away.
    ///
    ///   points  spacing  model error
    ///   21      0.153    0.0189
    ///   49      0.100    0.0081
    ///   81      0.078    0.0049
    ///
    /// 49 points reach 0.0081, half the drift floor, at 74 s of calibration. Going to 81 buys
    /// another 0.003, which is invisible next to a 0.026 floor. So 49 is where the curve stops
    /// paying. Collinear with the sampling term: 30 samples give 0.035/sqrt(30) = 0.0064, so
    /// the two contribute comparably and neither dominates.
    public static let calibrationGrid: [Point] = {
        let side = 7
        var grid: [Point] = []
        for row in 0..<side {
            for column in 0..<side {
                let x = 0.15 + 0.70 * Double(column) / Double(side - 1)
                let y = 0.20 + 0.64 * Double(row) / Double(side - 1)
                grid.append(Point(x, y))
            }
        }
        // The neutral strip is used for release, so it gets its own calibration point.
        grid.append(Point(0.50, 0.18))
        return grid
    }()

    /// Samples required per calibration point. 30 at 30 fps is one second of usable data.
    public static let samplesPerPoint = 30

    /// How much a point is trusted, from the spread of its own samples.
    ///
    /// A point collected while the eye was still arriving, or through a blink, has a wide
    /// spread, but today it weighs the same as a clean one. Huber shrinkage in the fit is a
    /// correction *after* the fact; down-weighting at collection is cheaper and measured
    /// 5% better on a bench with 15% of points collected badly (0.0080 to 0.0076).
    ///
    /// The weight is deliberately gentle — never below 0.25 — because a genuinely high-tremor
    /// user would otherwise have all their points suppressed, which is worse than including
    /// them all.
    public static func collectionWeight(sampleSpread: Double, referenceSpread: Double = 0.012) -> Double {
        guard sampleSpread.isFinite, sampleSpread >= 0, referenceSpread > 0 else { return 1 }
        let ratio = sampleSpread / referenceSpread
        return max(0.25, min(1, 1 / max(1, ratio * ratio)))
    }
    /// Time allowed for the eye to arrive and settle before sampling starts.
    public static let settleSeconds = 0.6

    public static let spaciousRegions = [
        Region("0", 0.025, 0.38, 0.45, 0.28),
        Region("1", 0.525, 0.38, 0.45, 0.28),
        Region("2", 0.025, 0.69, 0.45, 0.28),
        Region("3", 0.525, 0.69, 0.45, 0.28)
    ]

    public static let compactRegions = (0..<9).map { index in
        Region(String(index), 0.025 + Double(index % 3) * 0.325,
               0.38 + Double(index / 3) * 0.20, 0.30, 0.18)
    }
    private static let compactExtraIndices = [1, 3, 4, 5, 7]
    public static let compactExtraTargets = compactExtraIndices.map { index in
        let region = compactRegions[index]
        return Point(region.x + region.w / 2, region.y + region.h / 2)
    }

    public static func isNeutral(_ point: Point) -> Bool {
        (0...1).contains(point.x) && point.y >= 0 && point.y < 0.36
    }

    public let worstRegionHitRate: Double
    public let weakestRegionIndex: Int
    public let regionHitRates: [Double]
    public let rmse: Double
    public let worstError: Double
    public let worstJitter: Double

    public init?(fixations: [[Point]]) {
        guard fixations.count == Self.targets.count else { return nil }
        var errors: [Double] = []
        var jitters: [Double] = []
        var hitRates: [Double] = []
        for (index, samples) in fixations.enumerated() {
            let target = Self.targets[index]
            guard samples.count >= 12,
                  samples.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
            let count = Double(samples.count)
            let mean = Point(samples.reduce(0) { $0 + $1.x } / count,
                             samples.reduce(0) { $0 + $1.y } / count)
            errors.append(mean.distance(target))
            let variance = samples.reduce(0.0) { $0 + pow($1.distance(mean), 2) } / count
            jitters.append(sqrt(variance))
        }

        rmse = sqrt(errors.reduce(0.0) { $0 + $1 * $1 } / Double(errors.count))
        worstError = errors.max() ?? .infinity
        worstJitter = jitters.max() ?? .infinity
        for (index, samples) in fixations.enumerated() {
            let sigma = Self.uncertainty(error: rmse, jitter: jitters[index])
            let hits = samples.filter { point in
                guard index < Self.spaciousRegions.count else { return Self.isNeutral(point) }
                let evidence = Self.selectionEvidence(point, regions: Self.spaciousRegions, sigma: sigma)
                return evidence.accepted && evidence.best == index
            }.count
            hitRates.append(Double(hits) / Double(samples.count))
        }
        let weakest = hitRates.indices.min { hitRates[$0] < hitRates[$1] } ?? 0
        regionHitRates = hitRates
        weakestRegionIndex = weakest
        worstRegionHitRate = hitRates[weakest]
    }

    public static func uncertainty(error: Double, jitter: Double) -> Double {
        min(0.14, max(0.025, error / sqrt(2) * 0.65 + jitter))
    }

    /// The keyboard always provides at least two regions.
    public static func selectionEvidence(_ point: Point, regions: [Region], sigma: Double)
        -> (masses: [Double], best: Int, margin: Double, accepted: Bool) {
        let masses = regions.map { $0.mass(point, sigma: sigma) }
        let sorted = masses.indices.sorted { masses[$0] > masses[$1] }
        let best = sorted[0]
        let margin = masses[best] - masses[sorted[1]]
        let inside = (0...1).contains(point.x) && (0...1).contains(point.y)
        let accepted = inside && masses[best] > 0.38 && masses.reduce(0, +) > 0.42 && margin > 0.18
        return (masses, best, margin, accepted)
    }

    public var canVerifyCompact: Bool {
        layout == .compact
    }

    public func confirmsCompact(corners: [[Point]], extra: [[Point]]) -> Bool {
        guard canVerifyCompact, corners.count == Self.targets.count,
              extra.count == Self.compactExtraTargets.count else { return false }
        let indices = [0, 2, 6, 8] + Self.compactExtraIndices
        return zip(indices, Array(corners.prefix(4)) + extra).allSatisfy { index, samples in
            guard samples.count >= 12, samples.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return false }
            let count = Double(samples.count)
            let mean = Point(samples.reduce(0) { $0 + $1.x } / count,
                             samples.reduce(0) { $0 + $1.y } / count)
            let jitter = sqrt(samples.reduce(0.0) { $0 + pow($1.distance(mean), 2) } / count)
            let sigma = Self.uncertainty(error: rmse, jitter: jitter)
            let hits = samples.filter {
                let evidence = Self.selectionEvidence($0, regions: Self.compactRegions, sigma: sigma)
                return evidence.accepted && evidence.best == index
            }.count
            return jitter < 0.035 && Double(hits) / count >= 0.60
        }
    }

    public var layout: Layout {
        guard rmse < 0.20, worstError < 0.28, worstJitter < 0.11, worstRegionHitRate >= 0.60 else { return .unavailable }
        if rmse < 0.065, worstError < 0.085, worstJitter < 0.035 { return .compact }
        return .spacious
    }
}
