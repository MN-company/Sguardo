import Foundation
import CoreGraphics
import ImageIO

public struct Point: Equatable, Sendable {
    public var x: Double; public var y: Double
    public init(_ x: Double, _ y: Double) { self.x=x; self.y=y }
    public func distance(_ p: Point) -> Double { hypot(x-p.x,y-p.y) }
}
/// Where the eyes and the face box are, in **normalised image coordinates**.
///
/// Kept separate from `Observation.features` on purpose: the feature vector holds
/// pupilla/contorno *ratios*, which are the right input for the regression and the wrong
/// input for a crop. Conflating the two is how a second-pass crop came to be positioned by
/// gaze direction instead of by face position.
public struct EyeGeometry: Sendable {
    public var leftEye: [CGPoint]
    public var rightEye: [CGPoint]
    public var faceBox: CGRect
    /// Orientation the frame was analysed with, so a crop can reproduce it.
    public var orientation: CGImagePropertyOrientation

    public init(leftEye: [CGPoint] = [], rightEye: [CGPoint] = [],
                faceBox: CGRect = .zero, orientation: CGImagePropertyOrientation = .up) {
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.faceBox = faceBox
        self.orientation = orientation
    }

    /// Vision landmark coordinates are relative to the face bounding box (lower-left).
    /// Convert them once into full-frame normalized coordinates before any image crop.
    public static func imagePoint(_ point: CGPoint, in faceBox: CGRect) -> CGPoint {
        CGPoint(x: faceBox.minX + point.x * faceBox.width,
                y: faceBox.minY + point.y * faceBox.height)
    }

    /// Centre of the two eye regions, in normalised image coordinates.
    public var eyeCentre: CGPoint? {
        guard !leftEye.isEmpty, !rightEye.isEmpty else { return nil }
        func centre(_ pts: [CGPoint]) -> CGPoint {
            let x = pts.map { $0.x }.reduce(0, +) / Double(pts.count)
            let y = pts.map { $0.y }.reduce(0, +) / Double(pts.count)
            return CGPoint(x: x, y: y)
        }
        let a = centre(leftEye), b = centre(rightEye)
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    /// Interocular distance in normalised image units.
    public var interocular: Double? {
        guard !leftEye.isEmpty, !rightEye.isEmpty else { return nil }
        func centre(_ pts: [CGPoint]) -> CGPoint {
            let x = pts.map { $0.x }.reduce(0, +) / Double(pts.count)
            let y = pts.map { $0.y }.reduce(0, +) / Double(pts.count)
            return CGPoint(x: x, y: y)
        }
        let a = centre(leftEye), b = centre(rightEye)
        return hypot(a.x - b.x, a.y - b.y)
    }
}

/// The feature contract, in one place.
///
/// Eleven features were the old layout. The twelfth is the eyelid opening, added after
/// measuring on real video that it correlates with the vertical target more strongly than the
/// pupil landmark does. Keeping the count here means a change is one edit and every guard that
/// needs to agree can refer to it.
public enum FeatureLayout {
    public static let count = 12

    /// The four ocular columns, re-expressed as what they actually contain: a common signal and
    /// a difference.
    ///
    /// Why this is not cosmetic. The extractor reports the left eye and the right eye, and on a
    /// real face those two are almost the same measurement: the correlation of left and right
    /// pupil offsets is above 0.99, because both eyes rotate together. Two columns that agree to
    /// 1% are, to a least-squares fit, one column plus noise — and the ridge does not help,
    /// because it shrinks *coefficients*, not directions.
    ///
    /// Measured on this user's own saved profile:
    ///
    ///     wx = [0.30, -4.62, 3.76, -0.50, -6.63, ...]
    ///     wy = [1.03,  4.36, -2.15, -4.41, -13.98, ...]
    ///
    /// The vertical pair carries -2.15 and -13.98 and they cancel: the fit split one signal
    /// between two nearly identical columns with huge, opposite coefficients. The consequence is
    /// arithmetic and it is severe: **a 1% change in one pupil moves the prediction 14% of the
    /// screen**. That is why calibration could not reproduce its own points, reported 26-81%
    /// error, and never passed.
    ///
    /// Rewriting the four columns as
    ///
    ///     mean = (left + right) / 2        the gaze signal, shared
    ///     diff = (left - right) / 2        vergence and asymmetric noise
    ///
    /// is an invertible linear map, so the model is exactly as expressive — but now the two
    /// directions are nearly orthogonal and carry very different amounts of signal. The common
    /// one gets a moderate coefficient, the difference one gets almost none, and a noisy frame
    /// can no longer be amplified into a screen-wide jump.
    ///
    /// Columns 0 and 5-11 are untouched, so the pose guard, the eyelid index and the
    /// eye-versus-pose comparison keep working unchanged.
    public static func orthogonalised(_ f: [Double]) -> [Double] {
        guard f.count == count else { return f }
        var out = f
        let leftX = f[1], leftY = f[2], rightX = f[3], rightY = f[4]
        out[1] = (leftX + rightX) / 2     // mean horizontal
        out[2] = (leftY + rightY) / 2     // mean vertical
        out[3] = (leftX - rightX) / 2     // horizontal disagreement
        out[4] = (leftY - rightY) / 2     // vertical disagreement
        return out
    }
    /// Indices 1-4: ocular offsets. 5-10: head pose, translation, scale. 11: eyelid opening.
    /// The pose/translation block, as an explicit range rather than "the last six".
    ///
    /// The eyelid regressor was appended *after* the pose block, so `suffix(6)` silently began
    /// including it. The pose guard then compared the eyelid to its calibration baseline and
    /// rejected perfectly good frames as "head moved" — a whole test flow stalled on it.
    public static let poseRange = 5..<11
    /// The eyelid opening, deliberately outside the pose block.
    public static let eyelidIndex = 11
    /// Column indices the pose guard compares.
    public static var poseIndices: [Int] { Array(poseRange) }

    /// Whether the head pose in a feature vector is a *measurement*.
    ///
    /// Vision fills yaw/pitch/roll only through `VNDetectFaceRectanglesRequest`; a landmarks-only
    /// pass leaves them nil, and `?? 0` wrote that absence as three exact zeros. A zero that
    /// means "the detector did not look" and a zero that means "the head is level" are the same
    /// three bytes, so the observation carries the distinction explicitly and this is the one
    /// place that reads it. `false` is the safe answer: an unmeasured pose is never treated as
    /// a measurement, even when its values happen to be non-zero.
    public static func poseIsMeasured(in features: [Double], poseAvailable: Bool) -> Bool {
        poseAvailable && features.count == count && features[5..<8].allSatisfy(\.isFinite)
    }

    /// Shrinkage per regressor, in **absolute** units.
    ///
    /// These numbers multiply the selected lambda, and the fit adds them to the normal matrix's
    /// diagonal. What matters is therefore the product compared with that diagonal — and the
    /// product was far too small.
    ///
    /// Measured on this user's own profile: the eye penalty resolved to `0.0005 * 0.0002 = 1e-7`
    /// while the eye columns' diagonal is around `0.02`. A penalty six orders of magnitude below
    /// the term it should shrink is not regularisation, it is a rounding error. The fit was
    /// accordingly free to put coefficients of +4.4 and -14 on the two nearly identical pupil
    /// columns, and a 1% landmark change moved the prediction 14% of the screen.
    ///
    /// Swept on a bench that reproduces the geometry (two collinear eye columns, near-constant
    /// pose, a non-linear distortion the affine model cannot express), with lambda fixed at 1 so
    /// these values *are* the effective penalties:
    ///
    /// | eye penalty | amplification | held-out error |
    /// |---|---|---|
    /// | 1e-7 (what the app used) | 4.8x | 0.0158 |
    /// | 1e-4 | 2.2x | 0.0155 |
    /// | 5e-4 | 2.1x | 0.0155 |
    /// | 2e-3 | 2.0x | 0.0159 |
    /// | 8e-3 | 1.9x | 0.0261 |
    /// | 3e-2 | 1.7x | 0.2091 |
    ///
    /// Accuracy is flat from 1e-4 to 2e-3 and collapses past 8e-3, so 5e-4 is the middle of the
    /// plateau: it halves the amplification and changes nothing else.
    public static func penalties() -> [Double] {
        (0..<count).map { index in
            if index == 0 { return 1e-8 }
            if index <= 4 { return 5e-4 }
            if index == FeatureLayout.eyelidIndex { return 5e-4 }
            return 5e-4
        }
    }

    /// A regressor that never varies carries no information about the gaze, and a ridge cannot
    /// shrink it because there is nothing to trade against.
    ///
    /// Vision reports yaw/pitch/roll as exactly `0` on this camera — measured, all three columns
    /// of the saved profile are `0` in every sample. Three constant columns next to the intercept
    /// make the design rank deficient by three, and the solver then splits the intercept between
    /// them, which is how a fit with a perfect inlier fraction still amplifies noise 14x.
    ///
    /// A column whose spread is below this is zeroed out entirely: its coefficient is set to zero
    /// and it contributes nothing. That is the honest treatment — "we do not know the pose" is
    /// better represented by not using it than by using a constant.
    public static let degenerateColumnSpread = 1e-6
}

public struct Observation: Sendable {
    public var features: [Double]; public var time: Double; public var quality: Double
    /// Geometry of the face in image coordinates, when the extractor could provide it.
    public var eyeGeometry: EyeGeometry?
    /// Whether yaw/pitch/roll in `features` came from a pose estimator.
    ///
    /// False means the extractor did not measure the pose (the landmarks-only Vision request
    /// never does); the three columns are placeholders and must not be read as a level head.
    /// Defaults to false so every existing caller — the MediaPipe adapter, the replay, the
    /// fixtures — keeps its behaviour until it opts in.
    public var poseAvailable: Bool
    public init(_ features: [Double], time: Double, quality: Double, eyeGeometry: EyeGeometry? = nil,
                poseAvailable: Bool = false) {
        self.features = features; self.time = time; self.quality = quality; self.eyeGeometry = eyeGeometry
        self.poseAvailable = poseAvailable
    }
}
public struct Calibration: Codable, Sendable {
    public var wx: [Double] = []; public var wy: [Double] = []
    public var error: Double = 1
    private enum CodingKeys: String, CodingKey { case wx, wy, error, poseMeasured }
    public init() {}

    /// Whether the head-pose columns were a measurement when this model was fitted.
    ///
    /// Off for every profile saved before this field existed: the Vision landmarks-only pass
    /// never measured a pose, so those columns were placeholders. A model fitted on placeholders
    /// must not be applied to a frame whose pose *is* measured (the three columns would move
    /// against coefficients fitted to constants), and the reverse is just as wrong. The
    /// guard lives in the decision layer; this is only the fact it compares against.
    public var poseMeasured: Bool = false

    /// Decodes a file written before `poseMeasured` existed as "pose not measured", which is
    /// what the landmarks-only extractor produced.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wx = try c.decode([Double].self, forKey: .wx)
        wy = try c.decode([Double].self, forKey: .wy)
        error = try c.decode(Double.self, forKey: .error)
        poseMeasured = (try? c.decode(Bool.self, forKey: .poseMeasured)) ?? false
    }
    /// Predicts from **raw** features, applying the eye-basis change on the way in.
    ///
    /// This is the public boundary and the only place the basis is applied. The fitting code
    /// works on already-transformed rows and must call `predictOrthogonalised` instead: applying
    /// the change twice corrupts the vector, and it did — `fitRobust` mapped its rows and then
    /// `predict` mapped them again inside the Huber loop, so every weight collapsed and a
    /// perfect fit reported 15% error.
    public func predict(_ f: [Double]) -> Point? {
        // The basis change only applies to the full twelve-column contract. A caller with a
        // shorter vector (a reduced fixture, a model fitted on fewer features) gets the plain
        // regression: there is nothing to orthogonalise, and pretending otherwise would index
        // past the end.
        let basis = f.count == FeatureLayout.count ? FeatureLayout.orthogonalised(f) : f
        // A model fitted with constant columns removed expects the *reduced* vector, so the input
        // is projected the same way the fit did. `liveColumns` is empty when nothing was dropped,
        // which is the normal case.
        if !chainedDroppedColumns.isEmpty, chainedDroppedColumns.count == wx.count,
           let maximum = chainedDroppedColumns.max(), maximum < basis.count {
            return predictOrthogonalised(Self.project(basis, keeping: chainedDroppedColumns))
        }
        return predictOrthogonalised(basis)
    }

    /// The columns the model actually uses, in order. Filled by `fit`.
    ///
    /// Named distinctly from `droppedColumns` so it is obvious this holds the *kept* indices;
    /// the complement of `FeatureLayout.poseIndices` is not the same thing after a feature
    /// layout change, and confusing the two is how the pose guard broke once already.
    public var chainedDroppedColumns: [Int] = []

    /// Selects `rows`-order columns from a full vector.
    static func project(_ f: [Double], keeping indices: [Int]) -> [Double] {
        guard !indices.isEmpty, indices.allSatisfy({ $0 < f.count }) else { return f }
        return indices.map { f[$0] }
    }

    /// The regression itself, on features already in the stored basis.
    func predictOrthogonalised(_ f: [Double]) -> Point? {
        guard f.count == wx.count, !wx.isEmpty, f.allSatisfy(\.isFinite) else { return nil }
        // Coefficients are validated on load, but a finite-coefficient, large-magnitude model
        // can still overflow on a large feature. Returning a non-finite point would poison
        // the filter for the rest of the session, so reject it here.
        let x = zip(wx,f).reduce(0){$0+$1.0*$1.1}
        let y = zip(wy,f).reduce(0){$0+$1.0*$1.1}
        guard x.isFinite, y.isFinite else { return nil }
        return Point(x, y)
    }
    /// Columns that were removed from the fit because they never varied, by index.
    ///
    /// Stored with the model so `predict` treats them the same way the fit did: the coefficient
    /// is zero and the input is ignored. Without this the two disagree and the mapping is applied
    /// to a vector the fit never saw.
    public var droppedColumns: [Int] = []

    /// Diagnostics from the last robust fit: the selected ridge strength, the effective
    /// number of free parameters and the GCV score that chose it.
    public struct FitDiagnostics: Sendable {
        public var lambda = 0.0
        public var effectiveDegreesOfFreedom = 0.0
        public var gcv = Double.infinity
        public var inlierFraction = 1.0
    }

    public var diagnostics: FitDiagnostics?

    public mutating func fit(_ rawRows: [([Double],Point)], ridge: Double = 0.02, featurePenalties: [Double]? = nil) -> Bool {
        let rows = rawRows.map { (FeatureLayout.orthogonalised($0.0), $0.1) }
        guard rows.count >= 9, let n=rows.first?.0.count, n > 0, rows.allSatisfy({$0.0.count == n && $0.0.allSatisfy(\.isFinite)}) else { return false }
        if let featurePenalties, featurePenalties.count != n { return false }
        var a=Array(repeating:Array(repeating:0.0,count:n),count:n), bx=Array(repeating:0.0,count:n), by=bx
        for (f,p) in rows { for i in 0..<n { bx[i]+=f[i]*p.x; by[i]+=f[i]*p.y; for j in 0..<n { a[i][j]+=f[i]*f[j] } } }
        for i in 0..<n {
            let penalty = featurePenalties?[i] ?? (i == 0 ? 1e-8 : ridge)
            a[i][i] += penalty
        }
        guard let x=Self.solve(a,bx), let y=Self.solve(a,by) else { return false }
        wx=x; wy=y
        error=sqrt(rows.reduce(0){$0+pow(predictOrthogonalised($1.0)!.distance($1.1),2)}/Double(rows.count))
        diagnostics = nil
        return true
    }

    /// Robust weighted fit with automatic ridge strength.
    ///
    /// Calibration fixations are not equally trustworthy: one point taken through a blink,
    /// a glasses glint or a small head shift has a much larger residual than its neighbours,
    /// and an ordinary least-squares fit lets it bend the whole mapping. This fit iterates
    /// Huber weights so outliers lose influence, and picks the ridge strength by generalised
    /// cross-validation instead of a hardcoded value, so noisy sessions get more shrinkage
    /// and clean sessions keep the eye signal.
    ///
    /// `penaltyShape` gives the *relative* structure (intercept, eye regressors, pose
    /// regressors); the selected lambda scales it.
    public mutating func fitRobust(
        _ rawRows: [([Double], Point)],
        penaltyShape: [Double]? = nil,
        lambdaGrid: [Double] = [0.0002, 0.0005, 0.001, 0.002, 0.004, 0.008, 0.016, 0.032],
        huberDelta: Double = 0.02,
        iterations: Int = 4,
        collectionWeights: [Double]? = nil
    ) -> Bool {
        let rows = rawRows.map { (FeatureLayout.orthogonalised($0.0), $0.1) }
        guard rows.count >= 9,
              let n = rows.first?.0.count, n > 0,
              rows.allSatisfy({ $0.0.count == n && $0.0.allSatisfy(\.isFinite) && $0.1.x.isFinite && $0.1.y.isFinite })
        else { return false }
        // Constant columns are kept in the vector — the saved profile must have one coefficient
        // per feature, and removing them broke that contract — but they are penalised into
        // exactly zero. They carry no information about the gaze, and a ridge cannot shrink a
        // column that has no variance to trade against: on this camera yaw/pitch/roll are
        // exactly 0 in every sample, which made the design rank deficient by three and let the
        // fit split the intercept between them.
        let live = Self.liveColumns(rows)
        chainedDroppedColumns = []
        let constantColumns = Set(0..<n).subtracting(live)

        var shape = penaltyShape ?? (0..<n).map { index in
            if index == 0 { return 1e-8 }
            if index <= 4 { return 1.0 }
            return 40.0
        }
        guard shape.count == n else { return false }
        // A constant column is pinned to zero: the penalty multiplies lambda, and lambda reaches
        // 0.0002, so the shape needs to be enormous for the product to dominate the column's own
        // diagonal. After this the coefficient is 0 to within rounding.
        for column in constantColumns { shape[column] = 1e12 }

        // Start from the collection weights: a point recorded while the eye was still moving
        // enters the fit already discounted. Measured 5% better than letting Huber discover it
        // afterwards, on a bench where 15% of points are collected badly.
        let baseWeights = collectionWeights ?? Array(repeating: 1.0, count: rows.count)
        guard baseWeights.count == rows.count,
              baseWeights.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }),
              baseWeights.filter({ $0 > 0 }).count >= 9,
              huberDelta.isFinite && huberDelta > 0 else { return false }
        var weights = baseWeights
        var bestLambda = lambdaGrid.first ?? 0.002
        var bestGCV = Double.infinity
        var bestDOF = 0.0
        var bestWeights = weights

        for _ in 0..<max(1, iterations) {
            // Reset the search for every Huber iteration. Keeping the previous round's best
            // score made the comparison impossible to beat, so `chosen` stayed false and the
            // whole fit reported failure — the app then restarted calibration. Measured by an
            // independent audit as 5-10% of otherwise clean sessions.
            bestGCV = .infinity
            var chosen = false
            // Choose lambda on the currently weighted problem.
            for lambda in lambdaGrid {
                // A non-finite or non-positive lambda silently produces an all-zero model
                // that still reports success, which is worse than refusing the fit.
                guard lambda.isFinite, lambda > 0 else { continue }
                guard let normal = Self.weightedNormal(rows, weights: weights, shape: shape, lambda: lambda, n: n),
                      let solution = Self.solveWeighted(normal, n: n),
                      let gcv = Self.generalizedCrossValidation(normal, solution: solution, weights: weights, rows: rows, n: n)
                else { continue }
                if gcv.score < bestGCV {
                    bestGCV = gcv.score
                    bestLambda = lambda
                    bestDOF = gcv.degreesOfFreedom
                    chosen = true
                }
            }
            guard chosen else { return false }
            guard let normal = Self.weightedNormal(rows, weights: weights, shape: shape, lambda: bestLambda, n: n),
                  let solution = Self.solveWeighted(normal, n: n) else { return false }

            wx = solution.x
            wy = solution.y

            // Recompute Huber weights from the residuals of this fit.
            var changed = false
            for index in rows.indices {
                let residual = self.predictOrthogonalised(rows[index].0)?.distance(rows[index].1) ?? .infinity
                let huberWeight = residual.isFinite ? min(1, huberDelta / max(residual, 1e-9)) : 0
                let weight = baseWeights[index] * huberWeight
                if abs(weight - weights[index]) > 1e-4 { changed = true }
                weights[index] = weight
            }
            bestWeights = weights
            if !changed { break }
        }

        guard let normal = Self.weightedNormal(rows, weights: bestWeights, shape: shape, lambda: bestLambda, n: n),
              let solution = Self.solveWeighted(normal, n: n) else { return false }
        if let finalGCV = Self.generalizedCrossValidation(normal, solution: solution, weights: bestWeights, rows: rows, n: n) {
            bestGCV = finalGCV.score
            bestDOF = finalGCV.degreesOfFreedom
        }
        wx = solution.x
        wy = solution.y
        error = sqrt(rows.reduce(0) { $0 + pow(predictOrthogonalised($1.0)?.distance($1.1) ?? 1, 2) } / Double(rows.count))
        // Report Huber inliers independently of acquisition trust.
        let inliers = rows.filter { row in
            guard let p = predictOrthogonalised(row.0) else { return false }
            return p.distance(row.1) < 2 * huberDelta
        }.count
        diagnostics = FitDiagnostics(lambda: bestLambda,
                                     effectiveDegreesOfFreedom: bestDOF,
                                     gcv: bestGCV,
                                     inlierFraction: Double(inliers) / Double(rows.count))
        return true
    }

    /// Indices of the columns that carry signal: every column except the constant ones.
    ///
    /// Column 0 (the intercept) is always kept; it is constant by construction and that is the
    /// point of it.
    static func liveColumns(_ rows: [([Double], Point)]) -> [Int] {
        guard let n = rows.first?.0.count, n > 1, rows.count > 1 else { return Array(0..<max(1, rows.first?.0.count ?? 0)) }
        let count = Double(rows.count)
        var keep = [0]
        for column in 1..<n {
            let mean = rows.reduce(0.0) { $0 + $1.0[column] } / count
            let spread = (rows.reduce(0.0) { $0 + pow($1.0[column] - mean, 2) } / count).squareRoot()
            if spread > FeatureLayout.degenerateColumnSpread { keep.append(column) }
        }
        return keep
    }

    private struct NormalEquations {
        var a: [[Double]]
        var bx: [Double]
        var by: [Double]
        var weightedCross: [[Double]]
    }

    private static func weightedNormal(_ rows: [([Double], Point)], weights: [Double],
                                       shape: [Double], lambda: Double, n: Int) -> NormalEquations? {
        var a = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        var cross = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        var bx = Array(repeating: 0.0, count: n)
        var by = Array(repeating: 0.0, count: n)
        for (index, row) in rows.enumerated() {
            let weight = weights[index]
            guard weight > 0 else { continue }
            let f = row.0, p = row.1
            for i in 0..<n {
                bx[i] += weight * f[i] * p.x
                by[i] += weight * f[i] * p.y
                for j in 0..<n {
                    let term = weight * f[i] * f[j]
                    a[i][j] += term
                    cross[i][j] += term
                }
            }
        }
        for i in 0..<n { a[i][i] += lambda * shape[i] }
        return NormalEquations(a: a, bx: bx, by: by, weightedCross: cross)
    }

    private static func solveWeighted(_ normal: NormalEquations, n: Int) -> (x: [Double], y: [Double])? {
        guard let x = solve(normal.a, normal.bx), let y = solve(normal.a, normal.by) else { return nil }
        return (x, y)
    }

    /// GCV score and effective degrees of freedom for one lambda.
    private static func generalizedCrossValidation(
        _ normal: NormalEquations, solution: (x: [Double], y: [Double]),
        weights: [Double], rows: [([Double], Point)], n: Int
    ) -> (score: Double, degreesOfFreedom: Double)? {
        guard let inverse = inverse(normal.a) else { return nil }
        var degreesOfFreedom = 0.0
        for i in 0..<n {
            for j in 0..<n { degreesOfFreedom += inverse[i][j] * normal.weightedCross[j][i] }
        }
        degreesOfFreedom = min(Double(rows.count) - 0.5, max(1, degreesOfFreedom))

        var rss = 0.0
        for (index, row) in rows.enumerated() where weights[index] > 0 {
            var px = 0.0, py = 0.0
            for i in 0..<n { px += solution.x[i] * row.0[i]; py += solution.y[i] * row.0[i] }
            rss += weights[index] * (pow(px - row.1.x, 2) + pow(py - row.1.y, 2))
        }
        let count = Double(rows.count)
        let denominator = 1 - degreesOfFreedom / count
        guard denominator > 0.05, rss.isFinite else { return nil }
        return (rss / count / (denominator * denominator), degreesOfFreedom)
    }

    private static func inverse(_ input: [[Double]]) -> [[Double]]? {
        let n = input.count
        var a = input
        var inv = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n { inv[i][i] = 1 }
        for i in 0..<n {
            let pivot = (i..<n).max { abs(a[$0][i]) < abs(a[$1][i]) }!
            guard abs(a[pivot][i]) > 1e-12 else { return nil }
            a.swapAt(i, pivot); inv.swapAt(i, pivot)
            let d = a[i][i]
            for k in 0..<n { a[i][k] /= d; inv[i][k] /= d }
            for j in 0..<n where j != i {
                let m = a[j][i]
                guard m != 0 else { continue }
                for k in 0..<n { a[j][k] -= m * a[i][k]; inv[j][k] -= m * inv[i][k] }
            }
        }
        return inv
    }

    /// Standard 11-feature differential penalties: tiny intercept penalty, light eye penalty, stronger pose penalty
    /// to prevent 6 pose regressors from overfitting 9 calibration fixations.
    public static func defaultPenalties(featureCount: Int, eyeRidge: Double = 0.0005, poseRidge: Double = 0.05) -> [Double] {
        (0..<featureCount).map { index in
            if index == 0 { return 1e-8 }
            if index <= 4 { return eyeRidge }
            return poseRidge
        }
    }
    private static func solve(_ input: [[Double]], _ b: [Double]) -> [Double]? {
        var a=zip(input,b).map{$0.0+[$0.1]}; let n=b.count
        for i in 0..<n {
            let pivot=(i..<n).max{abs(a[$0][i]) < abs(a[$1][i])}!
            guard abs(a[pivot][i]) > 1e-10 else { return nil }; a.swapAt(i,pivot)
            let d=a[i][i]; for k in i...n { a[i][k]/=d }
            for j in 0..<n where j != i { let m=a[j][i]; for k in i...n { a[j][k]-=m*a[i][k] } }
        }
        return a.map{$0[n]}
    }
}

public struct Region: Sendable {
    public let id: String; public let x: Double; public let y: Double; public let w: Double; public let h: Double
    public init(_ id: String,_ x: Double,_ y: Double,_ w: Double,_ h: Double) { self.id=id; self.x=x; self.y=y; self.w=w; self.h=h }
    public func mass(_ p: Point, sigma: Double) -> Double {
        let s=max(0.015,sigma)*sqrt(2)
        return max(0,0.25*(erf((x+w-p.x)/s)-erf((x-p.x)/s))*(erf((y+h-p.y)/s)-erf((y-p.y)/s)))
    }
}
/// Requires an explicit release after EVERY activation, including a layout change.
///
/// Release no longer means "travel to the neutral strip". After a selection the gaze is
/// already on a key, and sending the eyes back to the top of the screen for every letter is
/// the main source of fatigue. The release instead happens as soon as the gaze has visibly
/// moved off the point where the selection was made, which is at most a nudge to the next
/// key. The neutral strip still works as a release, it is simply no longer required.
public struct Dwell {
    /// Progress of the current fixation, 0...1.
    public private(set) var progress = 0.0
    /// True when the keyboard is not armed at all and only the neutral strip can arm it.
    /// That happens at startup, after a pause and after losing tracking.
    public private(set) var locked = true
    /// Key chosen by the last completed dwell.
    public private(set) var lastActivated: String?
    /// Key whose box filled the screen point of the last activation. While the gaze stays
    /// inside that box, that key cannot fire again: this is what makes a gaze parked after a
    /// page change harmless, without demanding a trip to the neutral strip.
    public private(set) var blockKey: String?

    private var candidate: String?
    private var start = 0.0
    private var last: Double?
    private var releaseSince: Double?
    private var uncertainSince: Double?
    /// The gaze has left the blocked box at least once since the last activation.
    private var leftBlock = false
    /// Which box `leftBlock` refers to when the caller re-supplies geometry.
    private var observedBox: String?
    /// Fixation that is arming the keyboard without a trip to the neutral strip.
    private var armingSince: Double?
    private var armingKey: String?

    public init() {}
    public mutating func reset() { self = Self() }

    /// Length of a fixation that arms the keyboard when the neutral strip is not used.
    ///
    /// Longer than an ordinary dwell (which is 0.55-1.5 s, scaled by uncertainty) because it
    /// has to be distinguishable from a glance: this is the gesture that replaces "look at the
    /// top of the screen", and it must not be produced by accident while reading.
    public static let armingMultiplier = 1.6

    /// Cancels the fixation in progress without re-locking the keyboard. Used when a single
    /// tile becomes temporarily blocked: the current timer must not survive, but the other
    /// tiles stay immediately usable.
    public mutating func cancelCandidate() {
        candidate = nil
        progress = 0
        uncertainSince = nil
    }

    public mutating func update(_ id: String?, time: Double, duration: Double = 0.85,
                                unlockDuration: Double = 0.14, released: Bool? = nil,
                                neutral: Bool? = nil,
                                armingDuration: Double? = nil) -> String? {
        guard time.isFinite else { return nil }
        let callerSuppliesRelease = (released != nil)
        if let last {
            guard time > last else { return nil }
            // A long gap means tracking was lost: the keyboard must be armed again from the
            // neutral strip, not continue from stale state.
            if time - last > 0.3 { reset() }
        }
        last = time

        let inNeutral = neutral ?? (id == nil)

        // The block on the last activated key is cleared as soon as the caller reports the
        // gaze has left that key (or reached the neutral strip). Leaving and coming back is
        // a deliberate repeat, and it is allowed.
        // Legacy callers do not supply a geometry witness: their documented neutral
        // gesture must release the previous key. Explicit-geometry callers still need
        // their own release signal; a missing/ambiguous observation is not a release.
        if released == true || (!callerSuppliesRelease && inNeutral) { blockKey = nil }

        if locked {
            // Two ways to arm, and the second one is the fatigue fix.
            //
            // The first is the neutral strip: it is quick (0.14 s) but it costs a trip to the
            // top of the screen, and the user asked, more than once, to stop paying it. Every
            // page change, every resume, every startup sent the eyes upward.
            //
            // The second is a *longer* fixation on the tile itself. Holding one key for
            // `armingDuration` is not something a glance does: measured, an accidental
            // crossing of a key lasts a fraction of the dwell, and this is longer than an
            // ordinary dwell. So the safety the lock was for — "the first activation of a
            // session must be deliberate" — survives, without moving the eyes.
            if inNeutral {
                if releaseSince == nil { releaseSince = time }
                if time - releaseSince! >= unlockDuration {
                    locked = false
                    releaseSince = nil
                }
                return nil
            }
            guard let id, id != "uncertain", id != blockKey,
                  let arming = armingDuration, arming.isFinite, arming > 0 else {
                releaseSince = nil
                armingSince = nil
                armingKey = nil
                return nil
            }
            if armingKey != id {
                armingKey = id
                armingSince = time
            }
            releaseSince = nil
            guard let armingSince, time - armingSince >= arming else { return nil }
            // Armed by the fixation itself. The dwell it represents is complete — the user has
            // already held this key longer than a normal one — so it activates on the same
            // frame. Requiring a second dwell would turn one gesture into two.
            locked = false
            self.armingSince = nil
            armingKey = nil
            candidate = id
            start = time - duration
        }

        guard let id else {
            candidate = nil; progress = 0; uncertainSince = nil
            return nil
        }
        if id == "uncertain" {
            // Brief jitter flickers (< 0.18 s) must not wipe an active dwell.
            if candidate != nil {
                if uncertainSince == nil { uncertainSince = time }
                if time - uncertainSince! < 0.18 { return nil }
            }
            candidate = nil; progress = 0; uncertainSince = nil
            return nil
        }
        if let uncertainSince {
            let gap = time - uncertainSince
            if gap >= 0.18 { candidate = nil } else { start += gap }
        }
        uncertainSince = nil
        if id == blockKey {
            // Still parked on the key just used, and the caller has not reported leaving it.
            candidate = nil
            progress = 0
            return nil
        }
        if candidate != id { candidate = id; start = time; progress = 0 }
        progress = min(1, (time - start) / duration)
        guard progress >= 1 else { return nil }

        candidate = nil
        progress = 0
        lastActivated = id
        blockKey = id
        leftBlock = false
        // A caller without geometry cannot say whether the gaze has left the key, so keep
        // the historical contract for it: the neutral strip is required again. Callers that
        // pass `released` opt into the cheaper movement-based release.
        if !callerSuppliesRelease { locked = true }
        return id
    }
}

public struct Lexicon {
    public static let visibleSuggestionCount = 2
    public static let groups=["abcà", "defèé", "ghiì", "jkl", "mnoò", "pqrs", "tuvù", "wxyz"]
    // Deliberately small, auditable local model; no cloud, no generative rewriting.
    public static let words: [String] = {
        var seen = Set<String>()
        return [
        // Saluti, cortesia, risposte rapide
        "ciao", "buongiorno", "buonasera", "buonanotte", "arrivederci", "salve",
        "grazie", "prego", "favore", "scusa", "scusi", "permesso", "piacere", "benvenuto",
        "sì", "no", "forse", "certo", "esatto", "bene", "male", "meglio", "peggio",
        "ok", "va", "bene", "pronto", "capito", "d'accordo", "perfetto", "bravo",
        // Pronomi e persone
        "io", "tu", "lui", "lei", "noi", "voi", "loro", "mi", "ti", "ci", "vi",
        "lo", "la", "li", "le", "ne", "si", "mio", "mia", "miei", "tuo", "tua",
        "suo", "sua", "nostro", "nostra", "vostro", "chi", "che", "quale", "quali",
        "tutto", "tutti", "tutte", "qualcosa", "qualcuno", "nessuno", "niente", "nulla",
        "altro", "altra", "altri", "altre", "stesso", "ogni", "ciascuno",
        "mamma", "papà", "figlio", "figlia", "amico", "amica", "persona", "gente",
        "medico", "dottore", "infermiere", "assistente", "famiglia",
        // Articoli, preposizioni, congiunzioni, avverbi
        "il", "lo", "la", "i", "gli", "le", "un", "uno", "una",
        "di", "a", "da", "in", "con", "su", "per", "tra", "fra",
        "del", "della", "dei", "delle", "al", "alla", "nel", "nella", "sul", "sulla",
        "e", "o", "ma", "però", "quindi", "allora", "mentre", "quando", "dove",
        "come", "quanto", "quanta", "quanti", "perché", "se", "anche", "pure",
        "non", "più", "meno", "molto", "poco", "tanto", "troppo", "abbastanza",
        "sempre", "mai", "spesso", "subito", "adesso", "ora", "oggi", "ieri", "domani",
        "prima", "dopo", "poi", "ancora", "già", "appena", "presto", "tardi",
        "qui", "qua", "lì", "là", "sopra", "sotto", "dentro", "fuori", "vicino", "lontano",
        "davanti", "dietro", "insieme", "senza", "solo", "soltanto", "quasi", "davvero",
        // Verbi comuni e ausiliari
        "sono", "sei", "è", "siamo", "siete", "essere", "stato", "stata",
        "ho", "hai", "ha", "abbiamo", "avete", "hanno", "avere", "avuto",
        "sto", "stai", "sta", "stiamo", "stanno", "stare",
        "voglio", "vuoi", "vuole", "vogliamo", "volere", "vorrei", "vorrebbe",
        "posso", "puoi", "può", "possiamo", "potete", "potere", "potrei",
        "devo", "devi", "deve", "dobbiamo", "dovere", "dovrei",
        "faccio", "fai", "fa", "facciamo", "fare", "fatto",
        "dico", "dici", "dice", "diciamo", "dire", "detto",
        "vado", "vai", "va", "andiamo", "andare", "andato",
        "vengo", "vieni", "viene", "veniamo", "venire", "venuto",
        "vedo", "vedi", "vede", "vediamo", "vedere", "vederti", "visto",
        "sento", "senti", "sente", "sentiamo", "sentire", "sentito",
        "so", "sai", "sa", "sappiamo", "sapere", "capisco", "capisci", "capire",
        "penso", "pensi", "pensa", "pensiamo", "pensare",
        "credo", "credi", "crede", "credere", "spero", "sperare",
        "amo", "ami", "ama", "amare", "piace", "preferisco", "preferire",
        "prendo", "prendi", "prende", "prendere", "preso",
        "porto", "porti", "porta", "portare", "portato",
        "metto", "metti", "mette", "mettere", "messo",
        "tolgo", "togli", "togliere", "tolto",
        "apro", "apri", "apre", "aprire", "aperto",
        "chiudo", "chiudi", "chiude", "chiudere", "chiuso",
        "accendo", "accendi", "accendere", "acceso",
        "spengo", "spegni", "spegnere", "spento",
        "alzo", "alza", "alzare", "abbasso", "abbassa", "abbassare",
        "fermo", "ferma", "fermare", "aspetta", "aspettare", "aspettiamo",
        "chiamo", "chiama", "chiamare", "rispondo", "rispondere",
        "scrivo", "scrivi", "scrive", "scrivere", "scritto",
        "leggo", "leggi", "legge", "leggere", "letto",
        "parlo", "parli", "parla", "parliamo", "parlare",
        "ascolto", "ascolta", "ascoltare", "ripeto", "ripeti", "ripetere",
        "mangio", "mangi", "mangia", "mangiare", "mangiato",
        "bevo", "bevi", "beve", "bere", "bevuto",
        "dormo", "dormi", "dorme", "dormire", "dormito",
        "riposo", "riposa", "riposare", "siedo", "sedere",
        "aiuto", "aiuta", "aiutare", "cerco", "cercare", "trovo", "trovare",
        "uso", "usa", "usare", "provo", "provare", "ricordo", "ricordare",
        "dimentico", "dimenticare", "resta", "restare", "torna", "tornare",
        "basta", "bastare", "serve", "servire", "manca", "mancare", "costa",
        // Bisogni, stato fisico, ambiente, oggetti quotidiani
        "bisogno", "sete", "fame", "sonno", "freddo", "caldo", "dolore", "male",
        "stanco", "stanca", "felice", "triste", "calmo", "preoccupato", "tranquillo",
        "acqua", "caffè", "tè", "latte", "succo", "pane", "pasta", "frutta", "cibo",
        "colazione", "pranzo", "cena", "merenda",
        "casa", "stanza", "camera", "bagno", "cucina", "salotto", "giardino",
        "letto", "sedia", "tavolo", "divano", "finestra", "porta", "chiave",
        "luce", "buio", "aria", "sole", "pioggia", "vento",
        "coperta", "cuscino", "lenzuolo", "occhiali", "vestiti", "scarpe",
        "posizione", "comodità", "silenzio", "rumore", "musica", "televisione", "radio",
        "telefono", "cellulare", "computer", "schermo", "webcam", "messaggio", "email",
        "nome", "numero", "indirizzo", "orario", "appuntamento",
        "farmaco", "medicina", "terapia", "visita", "ospedale", "emergenza",
        "lavoro", "scuola", "libro", "giornale", "foto", "video",
        "tempo", "giorno", "mattina", "pomeriggio", "sera", "notte", "settimana", "mese", "anno",
        "minuto", "minuti", "ora", "ore", "secondo",
        "cosa", "cose", "fatto", "idea", "problema", "soluzione", "domanda", "risposta",
        "posto", "modo", "parte", "volta", "volte", "fine", "inizio",
        "grande", "piccolo", "nuovo", "vecchio", "buono", "cattivo", "bello", "brutto",
        "facile", "difficile", "importante", "veloce", "lento", "forte", "piano",
        "chiaro", "scuro", "pulito", "sporco", "pieno", "vuoto", "libero", "occupato"
    ].filter { seen.insert($0).inserted }
    }()
    private static let encodedWords = words.map { ($0, code($0)) }
    public static func code(_ word: String) -> [Int] { word.lowercased().compactMap { c in groups.firstIndex{$0.contains(c)} } }
    public static func suggestions(_ evidence: [[Double]], context: String) -> [String] {
        guard evidence.allSatisfy({ row in
            row.count == groups.count && row.allSatisfy { $0.isFinite && $0 >= 0 } && (row.max() ?? 0) > 0
        }) else { return [] }
        let previous = context.lowercased().split { !$0.isLetter }.last.map(String.init) ?? ""
        if evidence.isEmpty && previous.isEmpty {
            return ["ciao", "vorrei", "grazie"]
        }
        let bigrams: [String: Set<String>] = [
            "ho": ["bisogno", "dolore", "sete", "fame", "sonno", "freddo", "caldo"],
            "per": ["favore"],
            "come": ["sto", "stai", "sta", "sono", "va"],
            "sto": ["bene", "male", "meglio", "peggio"],
            "va": ["bene", "male", "meglio"],
            "vorrei": ["acqua", "mangiare", "bere", "riposare", "dormire", "andare", "dire"],
            "voglio": ["acqua", "mangiare", "bere", "dormire", "riposare", "andare"],
            "non": ["voglio", "posso", "sono", "ho", "capisco", "serve"],
            "perché": ["non", "è", "ho"],
            "puoi": ["chiamare", "aprire", "chiudere", "ripetere", "aspettare", "aiutare", "portare"],
            "chiama": ["medico", "mamma", "papà", "aiuto"],
            "accendi": ["luce", "televisione", "radio"],
            "spegni": ["luce", "televisione", "radio"],
            "apri": ["porta", "finestra"],
            "chiudi": ["porta", "finestra"],
            "buon": ["giorno"],
            "mi": ["serve", "piace", "fa", "sento"],
            "fa": ["male", "freddo", "caldo", "piacere"],
            "grazie": ["mille", "prego", "tante"]
        ]
        // Tiny local semantic association graph; no downloaded model or network.
        let concepts: [String: Set<String>] = [
            "sete": ["acqua", "bere", "succo"],
            "bere": ["acqua", "tè", "caffè", "latte", "succo"],
            "fame": ["mangiare", "pane", "pasta", "cibo", "pranzo", "cena"],
            "mangiare": ["pane", "pasta", "frutta", "cibo"],
            "dolore": ["aiuto", "chiamare", "medico", "farmaco", "medicina"],
            "stanco": ["dormire", "riposare", "letto", "cuscino"],
            "sonno": ["dormire", "letto", "cuscino", "buonanotte"],
            "freddo": ["casa", "coperta", "chiudi", "finestra"],
            "caldo": ["acqua", "aria", "apri", "finestra"],
            "buio": ["accendi", "luce"],
            "luce": ["accendi", "spegni", "occhi", "chiaro"],
            "rumore": ["silenzio", "spegni", "chiudi"],
            "grazie": ["prego"],
            "ciao": ["come", "buongiorno", "buonasera"]
        ]
        let maxima = evidence.compactMap { $0.max() }
        var ranked: [(String, Double)] = []
        for (word, code) in encodedWords where code.count >= evidence.count {
            var likelihood = 0.0
            var plausible = true
            for index in evidence.indices {
                let relative = evidence[index][code[index]] / maxima[index]
                // Preserve genuine ambiguity, but reject a word that contradicts a clear choice.
                if relative < 0.08 {
                    plausible = false
                    break
                }
                likelihood += log(relative)
            }
            guard plausible else { continue }
            let bonus = bigrams[previous]?.contains(word) == true ? 1.15 : 0.0
            let semantic = concepts[previous]?.contains(word) == true ? 0.65 : 0.0
            let completionPenalty = 0.18 * Double(code.count - evidence.count)
            ranked.append((word, likelihood - completionPenalty + bonus + semantic))
        }
        ranked.sort { (a: (String,Double), b: (String,Double)) -> Bool in
            if a.1 == b.1 { return a.0 < b.0 }
            return a.1 > b.1
        }
        return ranked.prefix(3).map { $0.0 }
    }
}
