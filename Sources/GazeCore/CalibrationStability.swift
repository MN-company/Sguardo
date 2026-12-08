import Foundation

/// Is a calibration usable, or does it turn landmark noise into cursor jumps?
///
/// The first version of this guard perturbed every input column by a fixed 0.01 and reported the
/// largest screen movement. Measured, it **rejected healthy calibrations**: on a realistic face
/// (eye columns spanning ±0.02, face box ±0.002, pose exactly 0) a 0.01 step on the face box is
/// five standard deviations — a change that cannot occur — and the guard read 3-8× on models whose
/// held-out error was 0.018, which is good.
///
/// The user's log is that failure exactly: `amplification 16.42, unstable_points 0`. The fixations
/// were clean; the measure of "unstable" was not.
///
/// The honest question is not "how far does the pointer move for an arbitrary input step" but
/// "how far does it move when this input moves by as much as it really moves". That is
/// scale-free, comparable across columns, and it is the quantity the user feels.
///
/// Measured on the same bench:
///
/// | model | fixed 0.01 step | per one sigma |
/// |---|---|---|
/// | healthy (12 runs) | 3.1 – 7.9× | **0.12 – 0.19** |
/// | the recorded degenerate profile | 8.2× | **0.465** |
///
/// The fixed step overlaps between the two groups, so no threshold on it can separate them. Per
/// sigma the groups are 2.5× apart, and the threshold sits between them.
public enum CalibrationStability {

    /// Largest screen movement, in screen fractions, produced by a **one-sigma** change in any
    /// single input feature.
    ///
    /// 0.30 is between the measured healthy band (0.12-0.19) and the measured degenerate profile
    /// (0.465). Above it, ordinary landmark noise moves the pointer a third of the screen, which
    /// is unusable; below it, the mapping is doing what a mapping should.
    public static let maximumSigmaAmplification = 0.30

    /// One-sigma amplification: the worst screen movement per standard deviation of each input.
    ///
    /// The spread is taken from the calibration's own fixations, so it describes *this* face on
    /// *this* camera rather than an assumption about scales. Columns with no spread are skipped
    /// — a constant input cannot move anything, and that is the correct answer for it.
    public static func sigmaAmplification(of calibration: Calibration,
                                          over rows: [([Double], Point)]) -> Double {
        guard let first = rows.first, rows.count > 2 else { return .infinity }
        let n = min(first.0.count, calibration.wx.count)
        guard n > 1 else { return .infinity }
        let count = Double(rows.count)

        var mean = [Double](repeating: 0, count: n)
        for row in rows { for i in 0..<n { mean[i] += row.0[i] } }
        mean = mean.map { $0 / count }

        var spread = [Double](repeating: 0, count: n)
        for i in 1..<n {
            var total = 0.0
            for row in rows { total += pow(row.0[i] - mean[i], 2) }
            spread[i] = (total / count).squareRoot()
        }

        guard let base = calibration.predict(mean) else { return .infinity }
        var worst = 0.0
        for i in 1..<n where spread[i] > 1e-9 {
            var probe = mean
            probe[i] += spread[i]
            guard let moved = calibration.predict(probe) else { continue }
            let distance = moved.distance(base)
            guard distance.isFinite else { return .infinity }
            worst = max(worst, distance)
        }
        return worst
    }

    /// True when the mapping turns ordinary landmark noise into an unusable pointer.
    public static func isDegenerate(_ calibration: Calibration,
                                    over rows: [([Double], Point)]) -> Bool {
        sigmaAmplification(of: calibration, over: rows) > maximumSigmaAmplification
    }
}
