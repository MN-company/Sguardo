import Foundation

/// A translation estimated at two explicit fixation targets. The second target
/// must independently agree with the first before the offset can be used.
public enum DriftCheck {
    public static let targets = [Point(0.30, 0.53), Point(0.70, 0.76)]

    public static func correction(first: [Point], second: [Point]) -> Point? {
        guard let a = stableMean(first), let b = stableMean(second) else { return nil }
        let offset = Point(targets[0].x - a.x, targets[0].y - a.y)
        let correctedSecond = Point(b.x + offset.x, b.y + offset.y)
        guard offset.distance(Point(0, 0)) <= 0.10,
              correctedSecond.distance(targets[1]) <= 0.035 else { return nil }
        return offset
    }

    private static func stableMean(_ samples: [Point]) -> Point? {
        guard samples.count >= 12,
              samples.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let count = Double(samples.count)
        let mean = Point(samples.reduce(0) { $0 + $1.x } / count,
                         samples.reduce(0) { $0 + $1.y } / count)
        let squaredError = samples.reduce(0.0) { $0 + pow($1.distance(mean), 2) }
        return sqrt(squaredError / count) <= 0.025 ? mean : nil
    }
}
