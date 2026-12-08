import Foundation

/// Second stage of the mapping: the part a linear model cannot say.
///
/// A ridge fit on twelve features is one global function of the face. The true relation between
/// what the camera sees and where the screen is, is not global:
///
/// - the lens is not perfectly rectilinear, so a straight line in the world bends on the sensor;
/// - the screen is seen at an angle, so equal screen distances shrink with depth;
/// - the eye sits off the optical axis, so the same eyeball rotation maps to different screen
///   offsets on the left and on the right of the display.
///
/// The consequence is a mapping that is right in the middle and a few percent off in a corner.
/// That error is *deterministic*, not noise: no filter, no longer dwell and no better pupil
/// estimate removes it, because it is a function of where you are looking. This is the error the
/// project kept calling "the mapping".
///
/// The calibration already measures it. Fifty fixations produce fifty pairs of
/// "what the linear mapping said" and "where the user actually was looking", and those pairs are
/// a picture of the error. This type reads the picture back as a smooth surface.
///
/// **Measured, three designs, same data, same held-out points** (49 lattice points, 36 held-out
/// points on a finer grid, cubic radial lens term plus a screen-perspective term, noise matched
/// to a real profile):
///
/// | distortion | linear error | bilinear grid | residual surface + iteration | direct surface |
/// |---|---|---|---|---|
/// | 0.25 | 0.0118 | −1% | −76% | **−79%** |
/// | 0.50 | 0.0256 | −5% | −74% | **−74%** |
/// | 1.00 | 0.0619 | −5% | −44% | **−44%** |
/// | 2.00 | 0.168 | +0% | −11% | **−13%** |
///
/// Two lessons are in that table. An interpolating grid is the wrong basis: a lens error is a
/// smooth low-order surface, and bilinear interpolation between 0.1-wide nodes is a straight
/// line where the truth is a curve — the curvature *is* the error being corrected. And the
/// residual form — storing the offset at the target and solving `target = prediction + F(target)`
/// by fixed point — needs an iteration whose convergence is not guaranteed: on the same data the
/// Jacobian of `F` reaches 0.97 at the user's own distortion, so the iteration crawls, and at
/// higher distortion it diverges and the stage has to be refused entirely.
///
/// Fitting the offset **at the prediction** removes both problems. It is one polynomial
/// evaluated once, no iteration, and it generalised on every case measured.
public struct ResidualSurface: Codable, Equatable, Sendable {

    public static let version = 3
    /// Number of monomials: cubic in two variables. Enough for a lens term (even order), a
    /// perspective term (mixed order) and an asymmetry term (odd order), well below the 49
    /// points that define it.
    public static let termCount = 10

    public var version: Int
    /// Coefficients of the correction offset, per axis.
    public var wx: [Double], wy: [Double]
    /// Box the normalisation refers to.
    public var x0: Double, x1: Double, y0: Double, y1: Double
    /// Fraction of the measured correction actually applied.
    public var gain: Double
    /// Held-out error before and after, on points that are not lattice nodes.
    public var holdoutBefore: Double
    public var holdoutAfter: Double
    public var accepted: Bool

    public init(wx: [Double], wy: [Double], x0: Double, x1: Double, y0: Double, y1: Double,
                gain: Double = 1, holdoutBefore: Double = 0, holdoutAfter: Double = 0,
                accepted: Bool = true) {
        self.version = Self.version
        self.wx = wx; self.wy = wy
        self.x0 = x0; self.x1 = x1; self.y0 = y0; self.y1 = y1
        self.gain = gain
        self.holdoutBefore = holdoutBefore
        self.holdoutAfter = holdoutAfter
        self.accepted = accepted
    }

    /// Largest correction the surface may apply on either axis.
    ///
    /// The clamp is a guard against nonsense, not a design parameter. The safety that matters is
    /// the held-out gate in `ResidualFieldDecision`: a surface is only installed when it improves
    /// error on points it was not fitted on, so the clamp can be loose enough to leave a real
    /// correction intact. It was 0.06, and measured, that truncated the stage exactly where it
    /// helped most: at the user's own distortion the largest residual is 0.16, so the clamp cut
    /// the correction and cost 27 points of improvement against 44 without it.
    public static let maximumCorrection = 0.20

    /// How far outside the measured box the correction fades to zero, as a screen fraction.
    ///
    /// A polynomial does not naturally stop: fitted on the lattice it keeps growing outside it,
    /// and the neutral strip sits just below the lattice. Fading over 0.10 means the correction
    /// is fully applied where it was measured, half-applied a little below, and gone before the
    /// strip — never extrapolated.
    public static let taperMargin = 0.10

    /// Basis at a point, in coordinates normalised to the measured box.
    public static func basis(_ p: Point, x0: Double, x1: Double, y0: Double, y1: Double) -> [Double] {
        let cx = (x0 + x1) / 2, cy = (y0 + y1) / 2
        let hx = max(1e-6, (x1 - x0) / 2), hy = max(1e-6, (y1 - y0) / 2)
        let u = (p.x - cx) / hx, v = (p.y - cy) / hy
        return [1, u, v, u * u, u * v, v * v, u * u * u, u * u * v, u * v * v, v * v * v]
    }

    /// Fits the surface to calibration points, as `target - prediction` against the prediction.
    ///
    /// `nodes` must be row-major, `side * side` entries, in the order
    /// `CalibrationQuality.calibrationGrid` produces. The order only matters to the extent that
    /// the caller's points are the lattice; the fit itself is order-free.
    public static func fit(nodes: [(predicted: Point, target: Point)],
                           side: Int = 7,
                           x0: Double, x1: Double, y0: Double, y1: Double) -> ResidualSurface? {
        guard side >= 3, nodes.count == side * side, x1 > x0, y1 > y0,
              nodes.allSatisfy({ $0.predicted.x.isFinite && $0.predicted.y.isFinite
                                 && $0.target.x.isFinite && $0.target.y.isFinite }) else { return nil }

        let terms = termCount
        guard nodes.count > terms + 2 else { return nil }

        var normal = Array(repeating: Array(repeating: 0.0, count: terms), count: terms)
        var bx = [Double](repeating: 0, count: terms)
        var by = [Double](repeating: 0, count: terms)
        for node in nodes {
            let b = basis(node.predicted, x0: x0, x1: x1, y0: y0, y1: y1)
            let rx = node.target.x - node.predicted.x
            let ry = node.target.y - node.predicted.y
            for i in 0..<terms {
                bx[i] += b[i] * rx
                by[i] += b[i] * ry
                for j in 0..<terms { normal[i][j] += b[i] * b[j] }
            }
        }
        // Ridge on the cubic terms only. On a regular lattice those monomials are close to
        // linearly dependent, and without a little shrinkage the fit trades a large cubic
        // coefficient against a large linear one — same error on the lattice, wildly different
        // behaviour between nodes.
        for i in 3..<terms { normal[i][i] += 0.02 }

        guard let wx = solve(normal, bx), let wy = solve(normal, by),
              wx.allSatisfy(\.isFinite), wy.allSatisfy(\.isFinite) else { return nil }
        return ResidualSurface(wx: wx, wy: wy, x0: x0, x1: x1, y0: y0, y1: y1)
    }

    /// The correction offset at a position, faded outside the measured box.
    public func offset(at p: Point) -> Point {
        guard gain > 0, wx.count == Self.termCount, wy.count == Self.termCount,
              p.x.isFinite, p.y.isFinite else { return Point(0, 0) }
        let b = Self.basis(p, x0: x0, x1: x1, y0: y0, y1: y1)
        var x = 0.0, y = 0.0
        for i in 0..<Self.termCount { x += wx[i] * b[i]; y += wy[i] * b[i] }
        guard x.isFinite, y.isFinite else { return Point(0, 0) }

        var taper = 1.0
        if p.x < x0 { taper = min(taper, 1 - (x0 - p.x) / Self.taperMargin) }
        if p.x > x1 { taper = min(taper, 1 - (p.x - x1) / Self.taperMargin) }
        if p.y < y0 { taper = min(taper, 1 - (y0 - p.y) / Self.taperMargin) }
        if p.y > y1 { taper = min(taper, 1 - (p.y - y1) / Self.taperMargin) }
        taper = max(0, min(1, taper))
        guard taper > 0 else { return Point(0, 0) }

        let scale = gain * taper
        return Point(min(Self.maximumCorrection, max(-Self.maximumCorrection, x)) * scale,
                     min(Self.maximumCorrection, max(-Self.maximumCorrection, y)) * scale)
    }

    /// Corrects a linear-mapping prediction. One polynomial, one evaluation.
    ///
    /// The correction was fitted against the prediction, so it applies at the prediction. No
    /// inversion, no fixed-point iteration, nothing that can fail to converge — which is exactly
    /// what the residual form could not promise.
    public func correct(_ prediction: Point) -> Point {
        guard prediction.x.isFinite, prediction.y.isFinite else { return prediction }
        let o = offset(at: prediction)
        guard o.x.isFinite, o.y.isFinite else { return prediction }
        return Point(prediction.x + o.x, prediction.y + o.y)
    }

    /// Root-mean-square correction over the measured box: how much this stage is doing.
    public var magnitude: Double {
        guard wx.count == Self.termCount else { return 0 }
        var total = 0.0
        var count = 0.0
        for row in 0...6 {
            for column in 0...6 {
                let p = Point(x0 + (x1 - x0) * Double(column) / 6,
                              y0 + (y1 - y0) * Double(row) / 6)
                let o = offset(at: p)
                total += o.x * o.x + o.y * o.y
                count += 1
            }
        }
        return count > 0 ? (total / count).squareRoot() : 0
    }

    private static func solve(_ input: [[Double]], _ b: [Double]) -> [Double]? {
        var a = zip(input, b).map { $0.0 + [$0.1] }
        let n = b.count
        for i in 0..<n {
            let pivot = (i..<n).max { abs(a[$0][i]) < abs(a[$1][i]) }!
            guard abs(a[pivot][i]) > 1e-12 else { return nil }
            a.swapAt(i, pivot)
            let d = a[i][i]
            for k in i...n { a[i][k] /= d }
            for j in 0..<n where j != i {
                let m = a[j][i]
                guard m != 0 else { continue }
                for k in i...n { a[j][k] -= m * a[i][k] }
            }
        }
        return a.map { $0[n] }
    }
}

/// Decides whether a residual surface earns its place.
///
/// The decision is made on points the surface was *not* fitted on: the five verification targets
/// from `CalibrationQuality.targets`. Those are deliberately different from the lattice, so they
/// measure generalisation rather than the training error the surface was built to minimise.
///
/// Two conditions, both required:
/// - the held-out error must fall by at least `minimumImprovement`. Measured, a surface fitted on
///   a clean calibration *hurts* by 3-7% — it describes noise, because there is nothing else in
///   the residuals to describe. A gate is therefore not optional;
/// - no single verification point may get worse by more than a *share of the error it started
///   with*, because a correction that helps four corners and ruins the fifth is not a correction.
///   A fixed tolerance in screen fractions cannot express that: at an honest model error of 15%
///   (this user's log), a point moving by 0.013 is noise, while at 2% it is the whole budget.
public enum ResidualFieldDecision {

    public static let minimumImprovement = 0.04
    /// How much worse a single point may get, as a fraction of the error before the field.
    ///
    /// Measured need: the log shows a field that improved the held-out error from 0.150 to 0.133
    /// (11%) and was refused because one point worsened by 0.013 against an absolute 0.004 limit.
    /// Relative to that model's own accuracy, 0.013 is under a tenth of one standard error.
    public static let maximumRegressionShare = 0.15
    /// Floor so a near-perfect calibration does not get a licence to ruin a point.
    public static let maximumRegressionFloor = 0.004

    public struct Verdict: Equatable, Sendable {
        public var accepted: Bool
        public var before: Double
        public var after: Double
        public var worstDelta: Double
        public var reason: String
    }

    public static func evaluate(base: [Point], target: [Point],
                                field: ResidualSurface) -> Verdict {
        guard !base.isEmpty, base.count == target.count else {
            return Verdict(accepted: false, before: 0, after: 0, worstDelta: 0, reason: "nessun punto")
        }
        var beforeSquared = 0.0, afterSquared = 0.0
        var worst = 0.0
        for index in base.indices {
            let b = base[index].distance(target[index])
            let a = field.correct(base[index]).distance(target[index])
            guard b.isFinite, a.isFinite else {
                return Verdict(accepted: false, before: 0, after: 0, worstDelta: 0,
                               reason: "valore non finito")
            }
            beforeSquared += b * b
            afterSquared += a * a
            worst = max(worst, a - b)
        }
        let n = Double(base.count)
        let before = (beforeSquared / n).squareRoot(), after = (afterSquared / n).squareRoot()
        if before <= 0 {
            return Verdict(accepted: false, before: before, after: after, worstDelta: worst,
                           reason: "calibrazione già esatta")
        }
        let improvement = (before - after) / before
        if improvement < minimumImprovement {
            return Verdict(accepted: false, before: before, after: after, worstDelta: worst,
                           reason: String(format: "guadagno %.1f%% sotto la soglia", improvement * 100))
        }
        let tolerance = max(maximumRegressionFloor, before * maximumRegressionShare)
        if worst > tolerance {
            return Verdict(accepted: false, before: before, after: after, worstDelta: worst,
                           reason: String(format: "un punto peggiora di %.3f (tolleranza %.3f)",
                                          worst, tolerance))
        }
        return Verdict(accepted: true, before: before, after: after, worstDelta: worst,
                       reason: String(format: "guadagno %.0f%% sui punti di verifica", improvement * 100))
    }
}
/// The same fixed mapping must be used for validation, drift and live tracking.
public enum CalibrationMapping {
    public static func correct(_ raw: Point, gain: Double, field: ResidualSurface?) -> Point {
        let gained = Point(0.5 + (raw.x - 0.5) * gain, 0.5 + (raw.y - 0.5) * gain)
        return field?.correct(gained) ?? gained
    }
}
