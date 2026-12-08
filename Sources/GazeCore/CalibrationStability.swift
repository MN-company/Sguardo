import Foundation

/// How far a 1% change in one input moves the prediction, in screen fractions.
///
/// This is the number that decides whether a calibration is *usable*, and it was missing.
/// A fit can reproduce its own points perfectly and still be unusable if it earned that fit by
/// putting huge, cancelling coefficients on two nearly identical columns: then a normal amount of
/// landmark noise is amplified into a screen-wide jump, and the pointer breaks while the reported
/// RMSE looks fine.
///
/// Measured on this user's saved profile (v8, left/right basis): **15.5x**. A 1% change in one
/// pupil landmark moved the prediction 15% of the screen. The calibration then failed to
/// reproduce even its own fifty points (26-81% error) because the residuals exploded and the
/// Huber weights collapsed — the fit was degenerate, not merely imprecise.
///
/// A well-conditioned fit sits at 2-3x, which is what the synthetic bench gives with the same eye
/// correlation and real landmark noise.
public enum CalibrationStability {

    /// Threshold above which a calibration is refused for being unstable rather than imprecise.
    ///
    /// 6x leaves room for a genuinely high-tremor user while catching the degenerate fits, which
    /// measured 15x. The number is a *guard*, not a tuning knob: going above it means the ridge
    /// could not tame the design, and the honest response is to ask for a new calibration rather
    /// than ship a mapping that turns noise into cursor jumps.
    public static let maximumAmplification = 6.0

    /// Worst amplification over the input columns of `probe`, measured at `step`.
    public static func amplification(of calibration: Calibration, around probe: [Double],
                                     step: Double = 0.01) -> Double {
        guard let base = calibration.predict(probe) else { return .infinity }
        var worst = 0.0
        for column in 1..<probe.count {
            var f = probe
            f[column] += step
            guard let moved = calibration.predict(f) else { continue }
            let distance = moved.distance(base) / step
            guard distance.isFinite else { return .infinity }
            worst = max(worst, distance)
        }
        return worst
    }

    /// True when the mapping turns ordinary landmark noise into an unusable pointer.
    public static func isDegenerate(_ calibration: Calibration, around probe: [Double]) -> Bool {
        amplification(of: calibration, around: probe) > maximumAmplification
    }
}
