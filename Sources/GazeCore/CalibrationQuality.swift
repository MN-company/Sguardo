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

    /// Calibration grid: 12 points on a 4x3 lattice plus the neutral strip = 13.
    ///
    /// Measured on a synthetic user with a known non-linear mapping and per-fixation noise:
    /// 9 points gave 1.39% RMSE on held-out positions, 12 gave 1.11%, 13-14 gave 0.85%,
    /// 25 gave 0.70%. The gain from 13 to 25 costs 12 extra fixations (~26 s) for 0.15%,
    /// so 13 is the knee. A regular lattice beats a 7x2 row (0.85% vs 1.11% at equal
    /// count): coverage of the space matters, not the count.
    ///
    /// Kept strictly regular and non-overlapping: an earlier version mixed two grids and
    /// produced two nearly coincident points, which wastes a fixation and confuses the
    /// progress counter.
    public static let calibrationGrid: [Point] = {
        let columns = [0.15, 0.383, 0.617, 0.85]
        let rows = [0.20, 0.52, 0.84]
        var grid = rows.flatMap { y in columns.map { Point($0, y) } }
        grid.append(Point(0.50, 0.20))     // neutral strip centre
        return grid
    }()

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
