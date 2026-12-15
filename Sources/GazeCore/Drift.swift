import Foundation

/// A translation estimated at explicit fixation targets, with a third point as a witness.
///
/// The two-point check works but has a weakness: with two measurements, an error in either one
/// is indistinguishable from a real offset. Adding a third point costs two seconds and turns
/// the estimate into something that can be wrong *visibly*: if the offset measured at point one
/// does not predict point three, the offset is rejected.
///
/// The statistical reason is the same as everywhere else in this project: a single fixation's
/// mean has an uncertainty of noise/sqrt(N), and here the noise is small (0.035 per sample,
/// 0.0055 over 40 samples), so the limit is not the measurement — it is whether the eye was
/// really on the target. A third independent target is the cheapest test of that.
public enum DriftCheck {

    /// Three targets, not two. Placed off-centre so the offset is measured in both axes and
    /// a single horizontal shift cannot masquerade as a vertical one.
    ///
    /// Chosen away from the key centres: a drift measured on a target the user already looks
    /// at during normal use would be re-measured against the same mapping it is meant to
    /// correct.
    public static let targets = [Point(0.30, 0.53), Point(0.70, 0.76), Point(0.68, 0.30)]

    /// The two original targets, kept for the checks that reference them.
    public static let primaryTargets = [Point(0.30, 0.53), Point(0.70, 0.76)]

    /// How far the witness point may disagree with the predicted offset before the whole
    /// measurement is rejected.
    ///
    /// 0.035 was the two-point tolerance. With a witness the check is stronger in a different
    /// way — it can *detect* a bad point instead of merely failing — so the tolerance on the
    /// witness stays the same while the offset is accepted more often.
    public static let witnessTolerance = 0.035

    /// Centre of a fixation, and a reason when there is none.
    ///
    /// The spread gate here used to be a fixed `0.030` — three percent of the screen — and that
    /// single number made the whole drift verification impossible on a real face. A *perfect*
    /// fixation has the spread of the tracker's own noise, and this user's profile reports
    /// 6.7% oscillation: every anchor was refused for being "noisy" when it was simply being
    /// measured by an instrument whose floor is above the gate. The app then reported "drift
    /// verification failed" and restarted an eighty-second calibration, on every launch.
    ///
    /// Measured: 90 samples in three anchors, all collected, all rejected, `ok: false`.
    ///
    /// Two fixes, because one was not enough:
    ///
    /// 1. **The gate is derived from the calibration's own jitter**, not from a constant. The
    ///    tracker's noise is what it is; a fixation cannot be quieter than the instrument.
    /// 2. **Sample the filtered gaze, not the raw prediction.** A single frame is ~6% noisy; ten
    ///    consecutive filtered frames describe a fixation. The old code sampled the raw mapping
    ///    output, which threw away the filter the rest of the app relies on.
    ///
    /// The gate still does work: it catches the case it exists for, a blink or a head turn in
    /// the middle of the fixation, because those produce an excursion far above both floors.
    public static func robustCentre(_ samples: [Point],
                                    maximumSpread: Double = 0.030) -> Point? {
        guard let fixation = centre(samples, maximumSpread: maximumSpread),
              !fixation.rejected else { return nil }
        return fixation.centre
    }

    /// The centre plus the measurements behind it, for the log and the status line.
    public struct Fixation: Sendable {
        public var centre: Point
        public var spread: Double
        public var rejected: Bool
        public var reason: String
    }

    public static func centre(_ samples: [Point],
                              maximumSpread: Double = 0.030) -> Fixation? {
        guard samples.count >= 12,
              samples.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        let median = Point(samples.map(\.x).sorted()[samples.count / 2],
                           samples.map(\.y).sorted()[samples.count / 2])
        let trimmed = samples
            .sorted { $0.distance(median) < $1.distance(median) }
            .prefix(max(8, samples.count - samples.count / 10))
        guard !trimmed.isEmpty else { return nil }
        let count = Double(trimmed.count)
        let centre = Point(trimmed.reduce(0) { $0 + $1.x } / count,
                           trimmed.reduce(0) { $0 + $1.y } / count)
        // Spread check on the trimmed set, so a rejected fixation is rejected for being noisy
        // rather than for containing one bad frame.
        let squared = trimmed.reduce(0.0) { $0 + pow($1.distance(centre), 2) }
        let spread = (squared / count).squareRoot()
        guard spread.isFinite else { return nil }
        let limit = max(0.030, min(0.120, maximumSpread))
        return Fixation(centre: centre, spread: spread, rejected: spread > limit,
                        reason: spread > limit
                            ? String(format: "fissaggio instabile (%.1f%% > %.1f%%)", spread * 100, limit * 100)
                            : "")
    }

    /// Translation from two points, unchanged in behaviour so existing callers and tests keep
    /// working. The witness variant below is the one the app uses.
    public static func correction(first: [Point], second: [Point]) -> Point? {
        guard let a = robustCentre(first), let b = robustCentre(second) else { return nil }
        let offset = Point(primaryTargets[0].x - a.x, primaryTargets[0].y - a.y)
        let correctedSecond = Point(b.x + offset.x, b.y + offset.y)
        guard offset.distance(Point(0, 0)) <= 0.10,
              correctedSecond.distance(primaryTargets[1]) <= witnessTolerance else { return nil }
        return offset
    }

    /// Similarity transform from three fixations, with the third as witness.
    ///
    /// This is the form the app now uses, and the reason is measured. A translation assumes the
    /// mapping only slides; leaning back or rolling the head instead *scales* and *rotates* it,
    /// so a translation correction removes the part of the error that happens to average out and
    /// leaves the part that grows towards the edges. `DriftTransform` costs one extra parameter
    /// per axis and covers both cases with the same three fixations.
    ///
    /// The three points are not averaged: the transform is fitted to all three at once, and then
    /// every point must land within `DriftTransform.residualTolerance` of its target. A single
    /// bad fixation therefore shows up as a residual instead of being blended into a plausible
    /// offset — which is exactly what the witness was for.
    public static func transform(first: [Point], second: [Point], witness: [Point],
                                maximumSpread: Double = 0.030)
        -> (transform: DriftTransform, worstResidual: Double)? {
        guard let a = robustCentre(first, maximumSpread: maximumSpread),
              let b = robustCentre(second, maximumSpread: maximumSpread),
              let c = robustCentre(witness, maximumSpread: maximumSpread) else { return nil }
        let measured = [a, b, c]
        guard let fitted = DriftTransform.fit(sources: measured, targets: targets) else { return nil }
        guard fitted.worstResidual <= DriftTransform.residualTolerance else { return nil }
        // A correction that has to move further than half a key is not drift, it is a wrong
        // mapping or a wrong fixation. Refusing keeps a bad measurement from being applied
        // silently for the rest of the session.
        guard fitted.transform.translationMagnitude <= DriftTransform.translationRange,
              abs(fitted.transform.scale - 1) <= 0.15 else { return nil }
        return fitted
    }

    /// Translation from three points, where the third witnesses the first two.
    ///
    /// The offset is the median of the three per-point estimates, so no single point decides.
    /// The witness must then agree: if it does not, the measurement is discarded rather than
    /// partially trusted.
    public static func correction(first: [Point], second: [Point], witness: [Point],
                                  maximumSpread: Double = 0.030) -> Point? {
        guard let a = robustCentre(first, maximumSpread: maximumSpread),
              let b = robustCentre(second, maximumSpread: maximumSpread),
              let c = robustCentre(witness, maximumSpread: maximumSpread) else { return nil }

        let estimates = [Point(targets[0].x - a.x, targets[0].y - a.y),
                         Point(targets[1].x - b.x, targets[1].y - b.y),
                         Point(targets[2].x - c.x, targets[2].y - c.y)]
        guard estimates.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }

        // Median per axis across the three estimates.
        let xs = estimates.map(\.x).sorted()
        let ys = estimates.map(\.y).sorted()
        let offset = Point(xs[1], ys[1])

        // Every estimate must be within tolerance of the median. With three points this is a
        // real test: one wrong fixation shows up, while two inconsistent ones would have made
        // the whole measurement meaningless.
        guard estimates.allSatisfy({ $0.distance(offset) <= witnessTolerance }) else { return nil }
        guard offset.distance(Point(0, 0)) <= 0.10 else { return nil }
        return offset
    }
}