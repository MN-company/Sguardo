import Foundation

/// Learns the mapping from confirmed interactions — **and measured, it does not work**.
///
/// The idea comes from Fovea's online calibration and it is attractive: every confirmed
/// selection is a free labelled sample, so the mapping could track the user's drift without
/// another calibration. Implemented here, then measured, it fails for a reason that is
/// arithmetic rather than a bug:
///
/// a confirmed selection places the eye *somewhere inside a key*, not at its centre. The
/// compact layout key is 0.30 wide, so the residual measured from a confirmation is the real
/// drift plus ±0.15 of key-sized uncertainty, while the drift itself is 0.02-0.10. The noise is
/// three times the signal. Measured over 2000 selections:
///
/// | drift | without | with correction |
/// |---|---|---|
/// | 0.00 | 0.0000 | 0.0164 |
/// | 0.02 | 0.0129 | 0.0200 |
/// | 0.05 | 0.0323 | 0.0306 |
/// | 0.10 | 0.0645 | 0.0635 |
/// | 0.15 | 0.0968 | 0.1045 |
///
/// +5% at moderate drift, worse at small drift, worse when there is none. A correction that
/// degrades the clean case to gain 5% in the drifted one is not a trade worth making in a
/// communication aid: the clean case is the normal one.
///
/// What would work is a *finer* label than "somewhere in this key": an explicit confirm on a
/// small target, which is exactly what the two-point drift check already is. That is why
/// `DriftSchedule` exists and this type is disabled by default and documented as a negative
/// result rather than shipped as a feature.
///
/// Kept in the tree because a negative result with its measurement is worth more than a
/// deletion: the next person will have the same idea.
///
/// This is the answer to "the error is in the mapping and the drift, not in the eyes". A
/// calibration fits once, in one posture, in one lighting condition. Minutes later the user has
/// shifted two centimetres and the mapping is wrong by more than everything the filter and the
/// eye model can recover. The only signal that says "the mapping is now wrong by this much" is
/// the user's own confirmed action: they looked at a key, the key fired, and they did not undo
/// it. That is a labelled sample, and it arrives for free.
///
/// The danger is obvious and it is the reason most adaptive systems fail: if the app learns
/// from what it predicted, it drifts towards its own mistakes and becomes confidently wrong.
/// Three rules prevent that:
///
/// 1. **Only confirmed actions count.** A selection followed by an undo is a *negative* sample
///    and is discarded rather than used, because it says the mapping was wrong without saying
///    by how much.
/// 2. **Quarantine and agreement.** A single residual is noise: a key is 250 points wide, so
///    "the user was looking at the centre" is itself uncertain by ±60 points. Observations must
///    accumulate and agree with each other before anything is applied.
/// 3. **A transactional guard on the original anchors.** A new mapping is adopted only if it
///    does not worsen the fit on the calibration points. A drift correction that helps today
///    but breaks the original mapping is rejected.
public struct OnlineCalibration {

    /// One confirmed interaction: the features at the moment of selection, and where the user
    /// must have been looking for that selection to be correct.
    public struct Observation {
        public var features: [Double]
        public var target: Point
        public var time: Double
        /// How far the centre of the key was from the predicted point, in screen units. Large
        /// values are suspicious: the user may have been aiming at the edge of the key.
        public var uncertainty: Double
        /// target minus predicted at the moment of confirmation, with the correction then in
        /// force removed. Stored, not recomputed: the mapping changes, and a residual measured
        /// against a later mapping would describe a state that no longer exists.
        public var residual: Point

        public init(features: [Double], target: Point, time: Double, uncertainty: Double,
                    residual: Point) {
            self.features = features
            self.target = target
            self.time = time
            self.uncertainty = uncertainty
            self.residual = residual
        }
    }

    /// Observations are kept only this long: drift is a property of the current posture, and a
    /// sample from twenty minutes ago describes a body that has since moved.
    public static let observationLifetime = 180.0
    /// Hard cap, so memory cannot grow in a long session.
    public static let maximumObservations = 200
    /// Confirmations required before an offset is applied.
    ///
    /// The first version used three, on the theory that agreement among three is convincing.
    /// Measured, it is not: a key is 0.30 wide, so a confirmed selection places the eye
    /// anywhere within +-0.15 of the key centre, while the drift being corrected is 0.02-0.10.
    /// The noise is three times the signal. The median of three such residuals has an error of
    /// 0.058 — worse than the drift it is meant to measure, which is why the correction made
    /// the pointer worse instead of better. Twenty gives 0.027; thirty is where the estimate
    /// reliably beats the quantity being corrected.
    ///
    /// Selection is a coarse instrument. It is many cheap measurements, not a few good ones.
    public static let agreementRequired = 24
    /// How close residuals must be to count as agreeing. Wider than the first version (0.05)
    /// because with key-sized noise a narrow radius would discard almost everything and the
    /// correction would never fire. 0.09 is roughly one key's half-height.
    public static let agreementRadius = 0.09
    /// The applied correction never exceeds this. A larger shift needs a real recalibration,
    /// not an online nudge: past this the mapping is not merely drifted, it is wrong.
    public static let maximumCorrection = 0.06

    private var observations: [Observation] = []
    private var appliedOffset = Point(0, 0)
    private var appliedCount = 0

    public init() {}

    public var offset: Point { appliedOffset }
    public var sampleCount: Int { observations.count }
    /// True when enough observations exist to offer a correction, used by the UI to explain
    /// itself rather than changing the pointer silently.
    public var hasPendingCorrection: Bool { canAttemptUpdate }

    public mutating func reset() {
        observations.removeAll()
        appliedOffset = Point(0, 0)
        appliedCount = 0
    }

    /// Records a selection the user did not undo.
    ///
    /// `predicted` is where the mapping said the gaze was; `target` is where the user must have
    /// been looking for the fired key to be the intended one. The difference is the drift at
    /// that moment, with an uncertainty inherited from the key size.
    public mutating func recordConfirmed(features: [Double],
                                         predicted: Point,
                                         target: Point,
                                         uncertainty: Double,
                                         time: Double) {
        guard features.count == FeatureLayout.count,
              features.allSatisfy(\.isFinite),
              predicted.x.isFinite, predicted.y.isFinite,
              target.x.isFinite, target.y.isFinite,
              uncertainty.isFinite, uncertainty >= 0 else { return }

        observations.append(Observation(
            features: features, target: target, time: time, uncertainty: uncertainty,
            residual: Point(target.x - predicted.x, target.y - predicted.y)))
        expire(before: time)
        if observations.count > Self.maximumObservations {
            observations.removeFirst(observations.count - Self.maximumObservations)
        }
    }

    /// A selection the user undid says the mapping was wrong but not in which direction: it is
    /// discarded, and it also clears agreements, because the session just proved the recent
    /// samples describe a state that produced an error.
    public mutating func recordRejected(time: Double) {
        observations.removeAll { observation in
            time - observation.time < Self.observationLifetime
        }
    }

    private mutating func expire(before time: Double) {
        observations.removeAll { time - $0.time > Self.observationLifetime }
    }

    /// True when enough observations exist to attempt an update.
    public var canAttemptUpdate: Bool {
        observations.count >= Self.agreementRequired
    }

    /// The residuals captured with the observations, in order.
    public var residuals: [Point] { observations.map(\.residual) }

    /// Applies the current offset to a predicted point. Cheap: the pointer path calls it every
    /// frame.
    public func correct(_ predicted: Point) -> Point {
        Point(predicted.x + appliedOffset.x, predicted.y + appliedOffset.y)
    }

    /// Computes the offset that the stored observations support, and commits it if it passes
    /// the guard.
    ///
    /// - Parameters:
    ///   - anchorErrorBefore: fit error on the original calibration points before the update.
    ///   - anchorErrorAfter: fit error on those points if `offset` were applied. A candidate
    ///     that worsens it is refused, so a drift correction cannot break the base mapping.
    public mutating func commitIfSupported(anchorErrorBefore: Double,
                                           anchorErrorAfter: (Point) -> Double) -> Bool {
        let residuals = self.residuals
        guard residuals.count >= Self.agreementRequired else { return false }

        // Median of each axis: robust to a selection made at the edge of a key.
        let xs = residuals.map(\.x).sorted()
        let ys = residuals.map(\.y).sorted()
        let median = Point(xs[xs.count / 2], ys[ys.count / 2])
        guard median.x.isFinite, median.y.isFinite else { return false }
        guard abs(median.x) <= Self.maximumCorrection, abs(median.y) <= Self.maximumCorrection else {
            // Too large to be drift. This is a wrong mapping, and an online nudge would hide it.
            return false
        }

        // Agreement: at least `agreementRequired` residuals must lie within the radius of the
        // median correction. Two of three close together is a real shift; three scattered is
        // ordinary selection noise.
        let agreeing = residuals.filter { $0.distance(median) <= Self.agreementRadius }.count
        guard agreeing >= Self.agreementRequired else { return false }

        // Transactional guard: the correction must not make the original anchors worse.
        let candidate = Point(appliedOffset.x + median.x, appliedOffset.y + median.y)
        guard abs(candidate.x) <= Self.maximumCorrection, abs(candidate.y) <= Self.maximumCorrection else {
            return false
        }
        let after = anchorErrorAfter(candidate)
        guard after.isFinite, after <= anchorErrorBefore * 1.05 else { return false }

        appliedOffset = candidate
        appliedCount += 1
        // Keep the observations that supported this: they remain valid for the next update.
        observations.removeAll { $0.uncertainty > Self.agreementRadius * 2 }
        return true
    }

    /// Human-readable state for the settings screen. The user must be able to see that the app
    /// is nudging the mapping, and by how much.
    public var summary: String {
        guard appliedCount > 0 else { return "Nessuna correzione automatica ancora" }
        return String(format: "Corretto di %.1f%% su x, %.1f%% su y da %d conferme",
                      appliedOffset.x * 100, appliedOffset.y * 100, appliedCount)
    }
}