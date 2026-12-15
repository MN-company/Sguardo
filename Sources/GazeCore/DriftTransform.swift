import Foundation

/// Drift, modelled as what it actually is: the mapping moving, not just sliding.
///
/// The existing check estimates a **translation** from fixation targets. Measured, that leaves
/// a specific error behind, and it is easy to reproduce: lean back ten centimetres and every
/// predicted point moves *away from the screen centre*, not sideways. A translation cannot
/// express that, so the correction removes the component that happens to average to zero and
/// leaves a proportional error at the edges — the pointer is right in the middle and wrong at
/// the sides, exactly the symptom the user reports as "drift".
///
/// Rotating the head about the view axis does the same thing in a different way: the mapping
/// turns, points near the roll centre stay put, and the corners swing.
///
/// A **similarity** transform — scale, rotation, translation, four numbers — covers both, and
/// still cannot do damage: it has four degrees of freedom, it is estimated from the same
/// fixations the translation used, and every parameter is clamped to a physically plausible
/// range. An affine transform would cover more, but two extra parameters estimated from three
/// points is fitting the measurement noise, and a shear has no cause in this geometry.
///
/// The fit is closed-form (centroid + complex ratio, i.e. the Umeyama solution in 2D), so there
/// is nothing to iterate and nothing to diverge.
public struct DriftTransform: Codable, Equatable, Sendable {

    public static let identity = DriftTransform(a: 1, b: 0, tx: 0, ty: 0)

    /// Complex coefficient: `a` the scale part, `b` the rotation part.
    /// A point maps as `x' = a*x - b*y + tx`, `y' = a*y + b*x + ty`.
    public var a: Double, b: Double
    public var tx: Double, ty: Double

    public init(a: Double, b: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.tx = tx; self.ty = ty
    }

    /// Scale factor implied by the coefficient.
    public var scale: Double { (a * a + b * b).squareRoot() }
    /// Rotation in radians.
    public var rotation: Double { atan2(b, a) }
    /// Translation magnitude from the identity, for reporting.
    public var translationMagnitude: Double { (tx * tx + ty * ty).squareRoot() }
    public var isIdentity: Bool { a == 1 && b == 0 && tx == 0 && ty == 0 }

    /// Bounds on what a single drift measurement is allowed to claim.
    ///
    /// These are not statistics, they are physics. A 15% change in apparent scale is roughly
    /// fifteen centimetres of head movement toward or away from the camera; beyond that the
    /// user did not drift, the measurement is wrong. The same for 4.6 degrees of roll.
    public static let scaleRange = 0.85...1.15
    public static let rotationRange = -0.08...0.08
    /// Half a centimetre of screen per fix.
    public static let translationRange = 0.10
    /// How far a fixation may sit from where the transform says it should be.
    ///
    /// Tighter than the old translation tolerance (0.035) on purpose: with four parameters and
    /// several points there is a real fit, so an inconsistent point now shows up as a residual
    /// instead of being absorbed into a plausible-looking offset.
    public static let residualTolerance = 0.028

    public func apply(_ p: Point) -> Point {
        guard p.x.isFinite, p.y.isFinite else { return p }
        let x = a * p.x - b * p.y + tx
        let y = a * p.y + b * p.x + ty
        guard x.isFinite, y.isFinite else { return p }
        return Point(x, y)
    }

    /// Inverse, so a measurement can be expressed relative to the transform currently in force
    /// instead of accumulating one transform on top of another.
    public func inverted() -> DriftTransform? {
        let denominator = a * a + b * b
        guard denominator > 1e-9, denominator.isFinite else { return nil }
        let ia = a / denominator, ib = -b / denominator
        let itx = -(ia * tx - ib * ty)
        let ity = -(ia * ty + ib * tx)
        guard itx.isFinite, ity.isFinite else { return nil }
        return DriftTransform(a: ia, b: ib, tx: itx, ty: ity)
    }

    /// Composition: `self` after `other`.
    public func concatenating(_ other: DriftTransform) -> DriftTransform {
        DriftTransform(a: a * other.a - b * other.b,
                       b: a * other.b + b * other.a,
                       tx: a * other.tx - b * other.ty + tx,
                       ty: a * other.ty + b * other.tx + ty)
    }

    /// Fits `measured → intended` from fixation pairs.
    ///
    /// `sources` are where the app said the gaze was when the user looked at `targets`. The
    /// returned transform is the one to apply *on top of* the current mapping, i.e. it corrects
    /// the prediction.
    ///
    /// Robustness: after the closed-form fit, the worst point is dropped once if its residual is
    /// beyond tolerance and at least three points remain. With exactly three points there is
    /// nothing to drop, and the fit is simply rejected when it does not agree — which is the
    /// behaviour the two-point check had, moved one dimension up.
    public static func fit(sources: [Point], targets: [Point]) -> (transform: DriftTransform,
                                                                   worstResidual: Double)? {
        guard sources.count == targets.count, sources.count >= 2 else { return nil }
        guard sources.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              targets.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }

        var remaining = Array(zip(sources, targets))
        var worst = Double.infinity

        for _ in 0..<2 {
            guard let transform = closedForm(remaining.map(\.0), remaining.map(\.1)) else { return nil }
            var residuals: [Double] = []
            for (source, target) in remaining {
                residuals.append(transform.apply(source).distance(target))
            }
            worst = residuals.max() ?? .infinity
            guard worst.isFinite else { return nil }
            // One drop, not a loop: dropping repeatedly turns a bad measurement into a
            // plausible one made of whatever is left.
            if worst > residualTolerance, remaining.count > 3,
               let worstIndex = residuals.indices.max(by: { residuals[$0] < residuals[$1] }) {
                remaining.remove(at: worstIndex)
                continue
            }
            return (transform, worst)
        }
        return nil
    }

    /// The Umeyama similarity solution for two point sets in 2D, without scale normalisation of
    /// the free parameters (the bounds are applied by the caller).
    private static func closedForm(_ sources: [Point], _ targets: [Point]) -> DriftTransform? {
        let n = Double(sources.count)
        guard n >= 2 else { return nil }
        let sx = sources.reduce(0.0) { $0 + $1.x } / n
        let sy = sources.reduce(0.0) { $0 + $1.y } / n
        let tx = targets.reduce(0.0) { $0 + $1.x } / n
        let ty = targets.reduce(0.0) { $0 + $1.y } / n

        var numeratorReal = 0.0, numeratorImag = 0.0, denominator = 0.0
        for index in sources.indices {
            let px = sources[index].x - sx, py = sources[index].y - sy
            let qx = targets[index].x - tx, qy = targets[index].y - ty
            // conj(p) * q, as a complex product.
            numeratorReal += px * qx + py * qy
            numeratorImag += px * qy - py * qx
            denominator += px * px + py * py
        }
        guard denominator > 1e-12, denominator.isFinite else { return nil }

        var a = numeratorReal / denominator
        var b = numeratorImag / denominator
        guard a.isFinite, b.isFinite else { return nil }

        // Clamp the linear part before computing the translation, so the translation is the one
        // that belongs to the clamp that is actually used.
        let scale = (a * a + b * b).squareRoot()
        let rotation = atan2(b, a)
        let clampedScale = min(scaleRange.upperBound, max(scaleRange.lowerBound, scale))
        let clampedRotation = min(rotationRange.upperBound, max(rotationRange.lowerBound, rotation))
        a = clampedScale * cos(clampedRotation)
        b = clampedScale * sin(clampedRotation)

        var ox = tx - (a * sx - b * sy)
        var oy = ty - (a * sy + b * sx)
        guard ox.isFinite, oy.isFinite else { return nil }
        let magnitude = (ox * ox + oy * oy).squareRoot()
        if magnitude > translationRange {
            let factor = translationRange / magnitude
            ox *= factor; oy *= factor
        }
        return DriftTransform(a: a, b: b, tx: ox, ty: oy)
    }

    /// Human-readable state, used by the status line and the log.
    public var summary: String {
        String(format: "scala %+.1f%% · rotazione %+.1f° · spostamento %.1f%%",
               (scale - 1) * 100, rotation * 180 / .pi, translationMagnitude * 100)
    }

    /// True when the transform is too close to identity to be worth applying.
    public var isNegligible: Bool {
        abs(scale - 1) < 0.002 && abs(rotation) < 0.002 && translationMagnitude < 0.003
    }
}