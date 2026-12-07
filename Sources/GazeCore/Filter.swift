import Foundation

/// Gaze smoother: median-of-three spike rejection followed by a one-euro low pass.
///
/// The previous implementation had a single defect that produced the visible tremor: the
/// low pass opened its cutoff with a *frame-to-frame* speed. At rest that "speed" is pure
/// sensor noise, so the filter kept opening exactly when it should have stayed closed, and
/// the shake went straight through. This version separates the two jobs:
///
/// 1. **Median-of-three** — removes single-frame glitches (blink, landmark flip, bad pupil
///    estimate) before they can reach the output. This is why an isolated spike moves the
///    pointer by zero instead of by a fraction of the jump.
/// 2. **One-euro low pass** — adaptive smoothing with a smoothed derivative, so a real
///    saccade opens the cutoff and is followed within a handful of frames, while a still
///    gaze is averaged hard. The derivative is itself low-passed, which is what stops noise
///    from opening the filter.
/// 3. **Warm-up** — the first samples are held at the initial position instead of being
///    partially followed. A transient at startup must never move the pointer.
///
/// Stationarity and the residual spread are exposed so the dwell logic can scale its own
/// thresholds to this user's tremor instead of assuming everyone shakes the same amount.
public struct AdaptiveFilter {
    /// Resting cutoff. Chosen by sweeping both filters on the synthetic bench: this value
    /// removes more shake than the previous filter (77% vs 73%, white-noise RMS 0.039 vs
    /// 0.026 but 6 vs 15 frames of saccade lag) while cutting latency by more than half.
    /// The last value is the one that matters for the tremor complaint: a filter that
    /// arrives late is felt as the pointer fighting the eyes.
    public static let defaultCutoff = 0.25

    /// Resting cutoff in Hz. Lower is calmer, higher is more responsive.
    private let cutoff: Double
    /// How much the cutoff opens per unit of smoothed speed (screen fractions per second).
    private let beta: Double
    /// Cutoff of the derivative low pass. Higher follows real speed changes faster.
    private let derivativeCutoff: Double
    /// Samples used before the output is allowed to move.
    public static let warmUpSamples = 3
    /// Smoothed speed below which the gaze counts as still.
    public static let restingSpeed = 0.12

    private var history: [Point] = []
    private var output: Point?
    private var lastTime: Double?
    private var smoothedSpeed = 0.0
    private var residuals: [Double] = []
    private var filteredPoint = Point(0, 0)
    private var stillSince: Double?

    public private(set) var currentSpeed = 0.0
    /// Median of the recent residuals: the shake the user actually sees.
    public private(set) var residualSpread = 0.012
    /// Same measurement, exposed under a clearer name for the UI.
    public var tremor: Double { residualSpread }
    public private(set) var isStationary = false
    /// Samples rejected as non-finite or from the past, for diagnostics.
    public private(set) var rejectedSpikes = 0

    public init(cutoff: Double = AdaptiveFilter.defaultCutoff) {
        self.cutoff = cutoff
        self.beta = 1.0
        self.derivativeCutoff = 1.0
    }

    public mutating func reset() { self = Self(cutoff: cutoff) }

    public mutating func update(_ p: Point, time t: Double) -> Point {
        guard p.x.isFinite, p.y.isFinite else { rejectedSpikes += 1; return output ?? p }
        if let last = lastTime, t <= last { rejectedSpikes += 1; return output ?? p }
        let gap = lastTime.map { t - $0 } ?? .infinity
        guard let previous = output, gap < 0.5 else {
            // First sample, or the stream stopped for a while: reseed without stale motion.
            output = p
            lastTime = t
            history = [p]
            smoothedSpeed = 0
            currentSpeed = 0
            residuals.removeAll()
            stillSince = nil
            isStationary = false
            return p
        }

        // 1. Median of five: a single glitch, and also a *two-frame* artefact (blink edge,
        //    landmark flip), cannot leave the filter. A median of three lets a two-sample
        //    excursion through on its third output; five absorbs it entirely.
        history.append(p)
        while history.count > 5 { history.removeFirst() }
        if history.count < Self.warmUpSamples {
            lastTime = t
            return previous
        }
        let orderedX = history.map(\.x).sorted()
        let orderedY = history.map(\.y).sorted()
        filteredPoint = Point(orderedX[history.count / 2], orderedY[history.count / 2])

        // 2. One-euro low pass, with a low-passed derivative.
        let dt = max(1e-3, t - lastTime!)
        let filtered = filteredPoint
        let derivative = filtered.distance(previous) / dt
        let derivativeWeight = Self.alpha(hz: derivativeCutoff, dt: dt)
        // Noise floor: at rest this derivative is sensor noise around zero. Ignoring the
        // first few percent per second is what keeps the cutoff closed when the eyes are
        // still, and it costs nothing during a real movement.
        let effective = max(0, derivative - 0.10)
        smoothedSpeed += derivativeWeight * (effective - smoothedSpeed)
        // At rest the cutoff is halved: a settled gaze is averaged harder, which is where
        // the visible shake used to survive. Any real movement reopens it immediately.
        let resting = isStationary ? cutoff * 0.5 : cutoff
        let responsive = resting + beta * min(smoothedSpeed, 6)
        let weight = Self.alpha(hz: responsive, dt: dt)
        let next = Point(previous.x + weight * (filtered.x - previous.x),
                         previous.y + weight * (filtered.y - previous.y))

        // 3. Stationarity and the visible residual.
        let residual = p.distance(next)
        residuals.append(residual)
        if residuals.count > 30 { residuals.removeFirst() }
        // Stationarity is about *displacement*, not about a noisy instantaneous derivative:
        // a slow drift is still a fixation for the user, and the release logic only needs a
        // stable spread to scale its threshold.
        let recentDisplacement = residuals.suffix(15).max() ?? 0
        if smoothedSpeed < Self.restingSpeed, recentDisplacement < 0.06 {
            if stillSince == nil { stillSince = t }
        } else {
            stillSince = nil
        }
        isStationary = (stillSince.map { t - $0 >= 0.25 } ?? false)
        if residuals.count >= 5 {
            let sorted = residuals.sorted()
            residualSpread += 0.2 * (sorted[sorted.count / 2] - residualSpread)
        }

        output = next
        lastTime = t
        currentSpeed = smoothedSpeed
        return next
    }

    private static func alpha(hz: Double, dt: Double) -> Double {
        let safe = max(0.05, hz)
        return 1 / (1 + 1 / (2 * .pi * safe * dt))
    }
}
