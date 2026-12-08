import Foundation

/// Offline candidate. No production profile is changed by these experiments.
public enum ExperimentalCalibration {
    public struct Row: Sendable {
        public let features: [Double]
        public let target: Point
        public let weight: Double
        public init(_ features: [Double], _ target: Point, weight: Double = 1) {
            self.features = features; self.target = target; self.weight = weight
        }
    }

    public struct Model: Sendable {
        public let mean: [Double]
        public let scale: [Double]
        public let columns: [Int]
        public let coefficients: [[Double]]
        public let featureCount: Int
        public let lambda: Double
        public func predict(_ features: [Double]) -> Point? {
            guard features.count == featureCount, features.allSatisfy(\.isFinite) else { return nil }
            let f = FeatureLayout.orthogonalised(features)
            var x = coefficients[0][0], y = coefficients[0][1]
            for (j, c) in columns.enumerated() {
                let v = (f[c] - mean[c]) / scale[c]
                x += v * coefficients[j + 1][0]; y += v * coefficients[j + 1][1]
            }
            return x.isFinite && y.isFinite ? Point(x, y) : nil
        }
    }

    /// Deterministic nested maximin order. Include all four outer corners, centre and neutral
    /// when available; the remaining points maximize distance from already selected points.
    /// Choose only by target geometry, never by held-out prediction errors.
    public static func nestedOrder(_ points: [Point]) -> [Int] {
        guard !points.isEmpty else { return [] }
        var remaining = Array(points.indices), order: [Int] = []
        let preferred = [Point(0.15, 0.20), Point(0.85, 0.84), Point(0.85, 0.20),
                         Point(0.15, 0.84), Point(0.50, 0.52), Point(0.50, 0.18)]
        for p in preferred where !remaining.isEmpty {
            let nearest = remaining.min { a, b in
                let da = points[a].distance(p), db = points[b].distance(p)
                return da == db ? a < b : da < db
            }!
            order.append(nearest); remaining.removeAll { $0 == nearest }
        }
        while !remaining.isEmpty {
            let next = remaining.max { a, b in
                let da = order.map { points[a].distance(points[$0]) }.min()!
                let db = order.map { points[b].distance(points[$0]) }.min()!
                return da == db ? a > b : da < db
            }!
            order.append(next); remaining.removeAll { $0 == next }
        }
        return order
    }

    /// Householder QR on [sqrt(W) X; sqrt(lambda) I], with both coordinate responses.
    /// Never constructs X^T X. Coefficients use standardised features; this is a different
    /// regularisation objective from the production absolute-penalty model, intentionally
    /// evaluated separately. Zero-variance features are removed; intercept is not penalised.
    public static func fit(_ rows: [Row], lambda: Double, huberDelta: Double? = nil,
                           iterations: Int = 4, columns allowedColumns: [Int]? = nil) -> Model? {
        guard rows.count >= 5, let n = rows.first?.features.count, n > 1,
              lambda.isFinite, lambda > 0, iterations > 0,
              rows.allSatisfy({ $0.features.count == n && $0.features.allSatisfy(\.isFinite)
                  && $0.target.x.isFinite && $0.target.y.isFinite && $0.weight.isFinite
                  && $0.weight >= 0 && $0.weight <= 1 }),
              rows.filter({ $0.weight > 0 }).count >= 5 else { return nil }
        if let huberDelta, !huberDelta.isFinite || huberDelta <= 0 { return nil }
        let allowed = allowedColumns ?? Array(1..<n)
        guard Set(allowed).count == allowed.count, allowed.allSatisfy({ $0 > 0 && $0 < n }) else { return nil }
        let basis = rows.map { FeatureLayout.orthogonalised($0.features) }
        let totalWeight = rows.map(\.weight).reduce(0, +)
        var mean = [Double](repeating: 0, count: n), scale = [Double](repeating: 1, count: n)
        var columns: [Int] = []
        for j in allowed {
            mean[j] = rows.indices.reduce(0.0) { $0 + rows[$1].weight * basis[$1][j] } / totalWeight
            let s = sqrt(rows.indices.reduce(0.0) { $0 + rows[$1].weight * pow(basis[$1][j] - mean[j], 2) } / totalWeight)
            if s.isFinite && s > 1e-6 { scale[j] = s; columns.append(j) }
        }
        guard !columns.isEmpty else { return nil }
        let design = basis.map { f in [1.0] + columns.map { (f[$0] - mean[$0]) / scale[$0] } }
        var weights = rows.map(\.weight)
        var result: Model?
        for iteration in 0..<(huberDelta == nil ? 1 : iterations + 1) {
            guard let c = solve(design, targets: rows.map(\.target), weights: weights, lambda: lambda) else { return nil }
            let model = Model(mean: mean, scale: scale, columns: columns, coefficients: c, featureCount: n, lambda: lambda)
            result = model
            guard let delta = huberDelta, iteration < iterations else { break }
            weights = rows.map { r in
                guard let p = model.predict(r.features) else { return 0 }
                return r.weight * min(1, delta / max(1e-12, p.distance(r.target)))
            }
        }
        return result
    }

    /// Leave-one-fixation-out; only training rows participate in selecting lambda.
    public static func select(_ rows: [Row], grid: [Double], huberDelta: Double? = nil,
                              columns: [Int]? = nil) -> Model? {
        guard rows.count >= 6 else { return nil }
        var best: (Double, Double)?
        for lambda in grid where lambda.isFinite && lambda > 0 {
            var sum = 0.0, mass = 0.0, valid = true
            for i in rows.indices where rows[i].weight > 0 {
                var train = rows; let held = train.remove(at: i)
                guard let model = fit(train, lambda: lambda, huberDelta: huberDelta, columns: columns),
                      let prediction = model.predict(held.features) else { valid = false; break }
                sum += held.weight * pow(prediction.distance(held.target), 2); mass += held.weight
            }
            guard valid, mass > 0, sum.isFinite else { continue }
            let score = sum / mass
            if best == nil || score < best!.1 { best = (lambda, score) }
        }
        return best.flatMap { fit(rows, lambda: $0.0, huberDelta: huberDelta, columns: columns) }
    }

    private static func solve(_ design: [[Double]], targets: [Point], weights: [Double], lambda: Double) -> [[Double]]? {
        guard let n = design.first?.count, n > 0, design.count == targets.count,
              weights.count == targets.count else { return nil }
        var a = design.indices.map { i -> [Double] in
            let w = sqrt(weights[i]); return design[i].map { $0 * w } + [targets[i].x * w, targets[i].y * w]
        }
        for j in 1..<n {
            var penalty = [Double](repeating: 0, count: n + 2)
            penalty[j] = sqrt(lambda); a.append(penalty)
        }
        let m = a.count
        guard m >= n else { return nil }
        for k in 0..<n {
            let norm = (k..<m).reduce(0.0) { hypot($0, a[$1][k]) }
            guard norm.isFinite, norm > 1e-12 else { return nil }
            let alpha = a[k][k] >= 0 ? -norm : norm
            var v = (k..<m).map { a[$0][k] }
            v[0] -= alpha
            let vn = v.reduce(0.0) { hypot($0, $1) }
            guard vn.isFinite, vn > 1e-12 else { return nil }
            v = v.map { $0 / vn }
            for j in k..<(n + 2) {
                let dot = v.indices.reduce(0.0) { $0 + v[$1] * a[k + $1][j] }
                for t in v.indices { a[k+t][j] -= 2 * v[t] * dot }
            }
            a[k][k] = alpha
            if k + 1 < m { for i in (k+1)..<m { a[i][k] = 0 } }
        }
        var result = Array(repeating: [0.0, 0.0], count: n)
        for i in (0..<n).reversed() {
            guard abs(a[i][i]) > 1e-12 else { return nil }
            for axis in 0..<2 {
                var value = a[i][n+axis]
                if i+1 < n { for j in (i+1)..<n { value -= a[i][j] * result[j][axis] } }
                result[i][axis] = value / a[i][i]
            }
        }
        return result.allSatisfy({ $0.allSatisfy(\.isFinite) }) ? result : nil
    }
}
