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

    /// Centre and radius of the circular pass used during calibration.
    ///
    /// A single horizontal sweep measures lag in one direction and, more importantly, says
    /// nothing about whether the mapping is *linear* across the screen. A circle visits both
    /// axes, both signs and all four quadrants in three seconds, which is the cheapest way to
    /// expose a gain error that the static grid cannot see (the grid is fitted to those points).
    public static let circleCentre = Point(0.5, 0.55)
    public static let circleRadius = 0.30
    /// One full turn, slow enough to follow without a saccade per frame.
    public static let circleDuration = 4.0

    /// Position on the circular pass at `progress` in 0...1. Starts at the top and goes
    /// clockwise, so the first movement is horizontal — the direction the eye tracks best.
    public static func circleTarget(at progress: Double) -> Point {
        let clamped = min(1, max(0, progress))
        let angle = clamped * 2 * .pi
        return Point(circleCentre.x + circleRadius * sin(angle),
                     circleCentre.y - circleRadius * cos(angle))
    }

    public static func target(at progress: Double) -> Point {
        let clamped = min(1, max(0, progress))
        return Point(start.x + (end.x - start.x) * clamped, start.y)
    }

    /// Fits the reported gaze against the ideal sweep.
    ///
    /// The model is deliberately minimal: `reported = target(t - latency)`, i.e. one unknown.
    /// Anything richer would fit the noise and hide the very defect we are looking for.
    /// Result of a circular pass: lag, and the gain error that a static grid cannot see.
    public struct Pursuit: Sendable {
        /// Best-fit delay in seconds.
        public var latency: Double
        /// Reported radius / true radius. 1.0 is correct; below means the pointer under-shoots.
        public var gain: Double
        /// Residual after removing the delay and the gain, as a fraction of the radius.
        public var residual: Double
        /// Rotation of the reported path, in degrees. A sign error shows up here.
        public var phase: Double
        public var isValid: Bool
        public var samples: Int

        public var summary: String {
            guard isValid else { return "Movimento non misurato" }
            return String(format: "Ritardo %.0f ms · ampiezza %.0f%% · fase %+.0f°",
                          latency * 1000, gain * 100, phase)
        }
    }

    /// Fits the circular pass.
    ///
    /// The model is one unknown of time plus two of shape: `reported ≈ c + g·R(dt) · target(t-dt)`
    /// where `g` is a scalar gain and `dt` the delay. Gain and phase are found from the complex
    /// correlation of the two paths — the textbook estimator, and it needs no iteration.
    public static func evaluatePursuit(
        samples: [(time: Double, target: Point, reported: Point)]
    ) -> Pursuit {
        guard samples.count >= 20, let origin = samples.first?.time else {
            return Pursuit(latency: 0, gain: 1, residual: 1, phase: 0, isValid: false,
                           samples: samples.count)
        }
        // Drop the first and last tenth: the eye accelerates at the start and stops at the end.
        let usable = samples.filter { sample in
            let progress = (sample.time - origin) / circleDuration
            return progress > 0.10 && progress < 0.92
        }
        guard usable.count >= 16 else {
            return Pursuit(latency: 0, gain: 1, residual: 1, phase: 0, isValid: false,
                           samples: usable.count)
        }

        func fit(latency: Double) -> (gain: Double, phase: Double, residual: Double) {
            // Ideal path delayed by `latency`.
            var sxx = 0.0, syy = 0.0, sxy = 0.0, n = 0.0
            var sumTargetX = 0.0, sumTargetY = 0.0, sumReportedX = 0.0, sumReportedY = 0.0
            for sample in usable {
                let progress = (sample.time - latency - origin) / circleDuration
                let ideal = circleTarget(at: progress)
                sumTargetX += ideal.x; sumTargetY += ideal.y
                sumReportedX += sample.reported.x; sumReportedY += sample.reported.y
                n += 1
            }
            guard n > 0 else { return (1, 0, 1) }
            let tx = sumTargetX / n, ty = sumTargetY / n
            let rx = sumReportedX / n, ry = sumReportedY / n
            var energy = 0.0, dot = 0.0, cross = 0.0
            for sample in usable {
                let progress = (sample.time - latency - origin) / circleDuration
                let ideal = circleTarget(at: progress)
                let a = Complex(real: ideal.x - tx, imaginary: ideal.y - ty)
                let b = Complex(real: sample.reported.x - rx, imaginary: sample.reported.y - ry)
                energy += a.real * a.real + a.imaginary * a.imaginary
                // conj(a) * b
                dot += a.real * b.real + a.imaginary * b.imaginary
                cross += a.real * b.imaginary - a.imaginary * b.real
            }
            guard energy > 1e-9 else { return (1, 0, 1) }
            let gain = ((dot * dot + cross * cross).squareRoot()) / energy
            let phase = atan2(cross, dot) * 180 / .pi
            // Residual: what is left after both corrections, as a fraction of the radius.
            var leftover = 0.0
            for sample in usable {
                let progress = (sample.time - latency - origin) / circleDuration
                let ideal = circleTarget(at: progress)
                let expected = Point(gain * (ideal.x - tx) + rx, gain * (ideal.y - ty) + ry)
                leftover += pow(sample.reported.distance(expected), 2)
            }
            _ = (sxx, syy, sxy)
            return (gain, phase, (leftover / n).squareRoot() / (circleRadius * 2))
        }

        var best = (latency: 0.0, gain: 1.0, phase: 0.0, residual: Double.infinity)
        for step in 0...24 {
            let latency = Double(step) * 0.010
            let candidate = fit(latency: latency)
            if candidate.residual < best.residual {
                best = (latency, candidate.gain, candidate.phase, candidate.residual)
            }
        }
        // The path must actually have been followed: a frozen pointer fits badly, and a pointer
        // that did not move at all is not a measurement.
        let reportedSpan = (usable.map { $0.reported.x }.max() ?? 0) - (usable.map { $0.reported.x }.min() ?? 0)
        let valid = best.residual.isFinite && best.residual < 0.45
            && reportedSpan > circleRadius * 0.5 && best.gain > 0.3 && best.gain < 2.5
        return Pursuit(latency: best.latency, gain: best.gain, residual: best.residual,
                       phase: best.phase, isValid: valid, samples: usable.count)
    }

    private struct Complex { var real: Double; var imaginary: Double }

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
