import Foundation

/// Moving-target check: measures the one error that static calibration points cannot see.
///
/// Why this exists, with numbers. A static grid samples the mapping "eye position → screen
/// position". If the pipeline lags the eye by L milliseconds, a *still* fixation shows no
/// error at all, because the reported position is constant either way. The lag only appears
/// while the gaze moves: an 80 ms lag over a 0.8 screen sweep is about 2.7% of the screen,
/// measured on the synthetic bench. No number of static points can detect that, which is why
/// adding more of them stopped helping past 13.
///
/// So this is a *diagnostic*, not a calibration step: it tells the user (and the log) whether
/// their pipeline leads or trails, and the answer is used to offset the prediction.
public struct MotionCheck {
    public struct Result: Equatable, Sendable {
        /// Lag between the reported gaze and the target, in seconds. Positive = the pointer
        /// trails the eyes.
        public var latency: Double
        /// Residual after removing the measured lag, as a fraction of the sweep.
        public var residual: Double
        /// True when the motion looked good enough to trust the measurement.
        public var isValid: Bool
        public var sampleCount: Int

        public var summary: String {
            guard isValid else { return "Movimento non misurato (campioni insufficienti)" }
            return String(format: "Ritardo %.0f ms · residuo %.1f%% dello schermo",
                          latency * 1000, residual * 100)
        }
    }

    /// Sweep geometry: a horizontal pass across the board, where the user has the most room
    /// and where an error in latency is easiest to separate from an error in gain.
    public static let start = Point(0.12, 0.55)
    public static let end = Point(0.88, 0.55)
    /// Target speed: slow enough that the user can follow with the eyes, fast enough that an
    /// 80 ms lag produces a visible offset.
    public static let duration = 1.6
    /// Samples closer than this to either end are discarded: the eyes decelerate there, and
    /// including them biases the fit.
    public static let edgeMargin = 0.12

    public static func target(at progress: Double) -> Point {
        let clamped = min(1, max(0, progress))
        return Point(start.x + (end.x - start.x) * clamped, start.y)
    }

    /// Fits the reported gaze against the ideal sweep.
    ///
    /// The model is deliberately minimal: `reported = target(t - latency)`, i.e. one unknown.
    /// Anything richer would fit the noise and hide the very defect we are looking for.
    public static func evaluate(samples: [(time: Double, target: Point, reported: Point)]) -> Result {
        // Keep only the middle of the sweep.
        let usable = samples.filter { sample in
            let progress = (sample.target.x - start.x) / (end.x - start.x)
            return progress > edgeMargin && progress < 1 - edgeMargin
        }
        guard usable.count >= 12 else {
            return Result(latency: 0, residual: 1, isValid: false, sampleCount: usable.count)
        }

        // Coarse search: 0-200 ms in 5 ms steps. Coarse is fine because the residual curve is
        // smooth in latency; a finer pass would add precision the sample count cannot support.
        // The sweep's own clock starts at its first sample, before the edge filter.
        let origin = samples.first?.time ?? 0
        var best: (latency: Double, residual: Double) = (0, .infinity)
        for step in 0...(200 / 5) {
            let latency = Double(step) * 0.005
            let residual = residualFor(latency: latency, samples: usable, origin: origin)
            if residual < best.residual { best = (latency, residual) }
        }

        // A stationary pointer is not a good tracking result: it is the absence of tracking.
        // The audit found that a frozen estimate was accepted as valid because the residual
        // only measured fit quality, and a constant series fits "target minus latency" quite
        // well at some shift. The reported gaze must therefore also *move* over the sweep, by
        // a reasonable fraction of the target's own travel.
        let reportedSpan = (usable.map { $0.reported.x }.max() ?? 0)
                          - (usable.map { $0.reported.x }.min() ?? 0)
        let targetSpan = abs(end.x - start.x)
        let followed = reportedSpan > targetSpan * 0.25

        let span = abs(end.x - start.x)
        return Result(latency: best.latency,
                      residual: best.residual / max(0.001, span),
                      isValid: followed && best.residual / max(0.001, span) < 0.15,
                      sampleCount: usable.count)
    }

    /// Mean squared error of the reported gaze against the sweep, shifted by `latency`.
    ///
    /// The origin is the **first sample of the whole sweep**, not of the filtered subset.
    /// Using the filtered subset moved the origin with the candidate latency, which cancelled
    /// the shift being measured and made every lag score identically zero.
    private static func residualFor(latency: Double, samples: [(time: Double, target: Point, reported: Point)],
                                    origin: Double) -> Double {
        var total = 0.0
        for sample in samples {
            let progress = (sample.time - latency - origin) / duration
            let expected = target(at: progress)
            total += pow(sample.reported.x - expected.x, 2)
        }
        return total / Double(samples.count)
    }

}
