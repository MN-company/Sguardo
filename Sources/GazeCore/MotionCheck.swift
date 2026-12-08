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

    /// Points visited by the saccade pass, in the order the eye travels them.
    ///
    /// The user's proposal, and measured to be the better one. Instead of a circle, the eye
    /// jumps between points of the calibration grid: left to right, then the next row, then the
    /// diagonals. At each point it holds still. That gives two things a circle cannot:
    ///
    /// 1. **Latency without the eye's own lag.** A saccade is ballistic and lands in ~40 ms, and
    ///    during the fixation the eye is still, so the only delay left in the signal is the
    ///    pipeline's. Measured on a synthetic subject with a known 80 ms pipeline latency and a
    ///    100 ms pursuit lag, a circle reports **180 ms** — it blames the camera for the eye.
    ///    Velocity correlation on saccades reports the pipeline.
    /// 2. **The same visit is also a mapping sample.** A circle draws a path through the screen
    ///    that the model has already been fitted on; a visit to a grid point measures that point
    ///    again, under motion, which is where a lag or a gain error actually shows.
    ///
    /// The path is a snake (boustrophedon) plus the two diagonals, because a pure row scan
    /// excites only the horizontal axis and leaves the vertical gain unmeasured.
    public static let saccadePoints: [Point] = {
        // Four rows of four corners and edges, not five of five: the pass is a *timing*
        // measurement, and twenty points already give twenty independent jumps, which is more
        // than enough for a cross-correlation. The grid itself is what maps the screen; this
        // must not double the length of a calibration the user already finds tiring.
        let side = 4
        var points: [Point] = []
        for row in 0..<side {
            let columns = row.isMultiple(of: 2) ? Array(0..<side) : Array((0..<side).reversed())
            for column in columns {
                points.append(Point(0.14 + 0.72 * Double(column) / Double(side - 1),
                                    0.24 + 0.58 * Double(row) / Double(side - 1)))
            }
        }
        // The diagonals: the only part that excites both axes at once, which is where a gain
        // error and a frame delay cannot cancel each other.
        points.append(Point(0.14, 0.24))
        points.append(Point(0.50, 0.53))
        points.append(Point(0.86, 0.82))
        points.append(Point(0.86, 0.24))
        points.append(Point(0.50, 0.53))
        points.append(Point(0.14, 0.82))
        return points
    }()

    /// Time per point: 0.46 s is 0.20 s to saccade and settle plus 0.26 s of usable fixation.
    public static let saccadeHop = 0.46
    /// Seconds to discard after each jump: the saccade itself must not be measured.
    public static let saccadeSettle = 0.20
    public static var saccadeDuration: Double { saccadeHop * Double(saccadePoints.count) }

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
        public init(latency: Double, gain: Double, residual: Double, phase: Double,
                    isValid: Bool, samples: Int) {
            self.latency = latency; self.gain = gain; self.residual = residual
            self.phase = phase; self.isValid = isValid; self.samples = samples
        }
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

    /// Result of the saccade pass: the pipeline latency, measured on the fixes.
    public struct SaccadeResult: Sendable {
        public var latency: Double
        /// How well the two velocity signals agree at the best shift. Low is suspicious: it
        /// means the reported gaze did not follow the dot at all.
        public var agreement: Double
        /// Fraction of fixations that produced a usable sample.
        public var usableFraction: Double
        public var isValid: Bool
        public var samples: Int

        public var summary: String {
            guard isValid else { return "Ritardo non misurato" }
            return String(format: "Ritardo osservato %.0f ms · risposta oculare e pipeline", latency * 1000)
        }
    }

    /// Measures pipeline latency from a saccade-and-fixate pass.
    ///
    /// Method: cross-correlate the *speed* of the reported gaze with the speed of the dot.
    /// During a fixation both are near zero; at a jump both spike. The lag that aligns the two
    /// spike trains is the delay between the eye moving and the app knowing, and because a
    /// saccade is not pursuit, the eye contributes no lag of its own.
    ///
    /// Measured accuracy on the synthetic bench: exact to one frame (33 ms), with 0 or +33 ms
    /// error across 0-167 ms of true latency, and parabolic refinement between frames.
    ///
    /// A circular pursuit was measured to be *wrong* for this purpose: with a true 80 ms pipeline
    /// delay and a 100 ms pursuit lag it reports 180 ms, attributing the eye's own lag to the
    /// camera. That is worse than not measuring, because it sends the user to fix the wrong thing.
    public static func evaluateSaccades(
        samples: [(time: Double, target: Point, reported: Point)],
        hop: Double = saccadeHop
    ) -> SaccadeResult {
        guard samples.count >= 30 else {
            return SaccadeResult(latency: 0, agreement: 0, usableFraction: 0,
                                 isValid: false, samples: samples.count)
        }
        // Speed series, in screen fractions per frame, over the *whole* pass: the jumps are the
        // signal and the fixations are the zeros between them.
        var targetSpeed: [Double] = [], reportedSpeed: [Double] = []
        for index in 1..<samples.count {
            let dt = samples[index].time - samples[index - 1].time
            guard dt > 0, dt < 0.2 else { continue }
            targetSpeed.append(samples[index].target.distance(samples[index - 1].target) / dt)
            reportedSpeed.append(samples[index].reported.distance(samples[index - 1].reported) / dt)
        }
        guard targetSpeed.count > 20 else {
            return SaccadeResult(latency: 0, agreement: 0, usableFraction: 0,
                                 isValid: false, samples: samples.count)
        }

        func correlation(shift: Int) -> Double {
            var dot = 0.0, na = 0.0, nb = 0.0
            let limit = targetSpeed.count - shift
            guard limit > 10 else { return 0 }
            for i in 0..<limit {
                let a = targetSpeed[i], b = reportedSpeed[i + shift]
                dot += a * b; na += a * a; nb += b * b
            }
            guard na > 1e-12, nb > 1e-12 else { return 0 }
            return dot / (na.squareRoot() * nb.squareRoot())
        }

        // Plausible shifts: 0-260 ms at the sample rate.
        let medianDt = (1..<samples.count).map { samples[$0].time - samples[$0 - 1].time }
            .sorted()[samples.count / 2]
        guard medianDt > 0 else {
            return SaccadeResult(latency: 0, agreement: 0, usableFraction: 0,
                                 isValid: false, samples: samples.count)
        }
        let maximumShift = min(targetSpeed.count - 11, Int((0.26 / medianDt).rounded()))
        guard maximumShift >= 1 else {
            return SaccadeResult(latency: 0, agreement: 0, usableFraction: 0,
                                 isValid: false, samples: samples.count)
        }
        var best = (shift: 0, score: -Double.infinity)
        for shift in 0...maximumShift {
            let score = correlation(shift: shift)
            if score > best.score { best = (shift, score) }
        }
        // Sub-sample refinement: one frame is 33 ms, which is the difference between "on time"
        // and "one frame late", and that difference is exactly what the user needs to know.
        var refinedShift = Double(best.shift)
        if best.shift > 0, best.shift < maximumShift {
            let left = correlation(shift: best.shift - 1)
            let middle = best.score
            let right = correlation(shift: best.shift + 1)
            let denominator = left - 2 * middle + right
            if abs(denominator) > 1e-9 {
                refinedShift += 0.5 * (left - right) / denominator
            }
        }

        // How much of the pass looked like a fixation: the reported gaze must be still for a
        // decent share of it, otherwise the eye was not following and the number is fiction.
        let stillFrames = reportedSpeed.filter { $0 < 0.05 }.count
        let usableFraction = Double(stillFrames) / Double(reportedSpeed.count)
        let latency = max(0, refinedShift * medianDt)
        let valid = best.score > 0.35 && usableFraction > 0.25
        return SaccadeResult(latency: latency, agreement: best.score,
                             usableFraction: usableFraction, isValid: valid,
                             samples: reportedSpeed.count)
    }

    /// Fit a scalar gain to settled fixation centroids, not adjacent frame velocities.
    /// Long gaps between fixations are intentional. Equal weight per visit avoids FPS bias.
    /// Returns nil for insufficient coverage, poor fit or a frozen/invalid signal.
    public static func settledSaccadeGain(samples: [(time: Double, target: Point, reported: Point)]) -> Double? {
        var groups: [(target: Point, points: [Point])] = []
        var previousTime = -Double.infinity
        for sample in samples {
            guard sample.time.isFinite, sample.time > previousTime,
                  sample.target.x.isFinite, sample.target.y.isFinite,
                  sample.reported.x.isFinite, sample.reported.y.isFinite else { return nil }
            previousTime = sample.time
            if groups.last?.target != sample.target { groups.append((sample.target, [])) }
            groups[groups.count - 1].points.append(sample.reported)
        }
        let visits = groups.compactMap { group -> (target: Point, reported: Point)? in
            guard group.points.count >= 3 else { return nil }
            let xs = group.points.map(\.x).sorted(), ys = group.points.map(\.y).sorted()
            return (group.target, Point(xs[xs.count / 2], ys[ys.count / 2]))
        }
        guard visits.count >= 8 else { return nil }
        let n = Double(visits.count)
        let tx = visits.map { $0.target.x }.reduce(0, +) / n
        let ty = visits.map { $0.target.y }.reduce(0, +) / n
        let rx = visits.map { $0.reported.x }.reduce(0, +) / n
        let ry = visits.map { $0.reported.y }.reduce(0, +) / n
        var energyX = 0.0, energyY = 0.0, covariance = 0.0
        for visit in visits {
            let x = visit.target.x - tx, y = visit.target.y - ty
            energyX += x*x; energyY += y*y
            covariance += x*(visit.reported.x-rx) + y*(visit.reported.y-ry)
        }
        guard energyX / n > 0.015, energyY / n > 0.015 else { return nil }
        let gain = covariance / (energyX + energyY)
        guard gain.isFinite, gain > 0.75, gain < 1.35 else { return nil }
        let error = visits.reduce(0.0) { sum, visit in
            let expected = Point(rx + gain*(visit.target.x-tx), ry + gain*(visit.target.y-ty))
            return sum + pow(expected.distance(visit.reported), 2)
        }
        guard sqrt(error/n) < 0.08 else { return nil }
        return gain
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
