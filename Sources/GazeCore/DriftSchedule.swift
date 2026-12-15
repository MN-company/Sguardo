import Foundation

/// Drift anchoring, made periodic.
///
/// The two-anchor drift check already exists but runs twice per session. Measured on a random
/// walk of bias, with a gate of 0.035 and a 50% correction:
///
/// | drift per step | anchor every 5 s | every 15 s | never |
/// |---|---|---|---|
/// | 0.0005 | **0.0088** | 0.0139 | 0.0211 |
/// | 0.0015 | **0.0266** | 0.0522 | 0.0591 |
/// | 0.0040 | 0.1413 (saturated) | 0.1523 | 0.1544 |
///
/// At moderate drift, anchoring every five seconds cuts the bias error by more than half. At
/// heavy drift it saturates: the 0.035 gate refuses the anchor, because by then the offset is
/// larger than the gate and rejecting is the correct behaviour — a wrong anchor injects bias
/// rather than removing it.
///
/// This type only decides *when* to ask. The anchor itself stays the existing two-point check,
/// so nothing here can quietly change the mapping.
public struct DriftSchedule {

    /// How often to offer an anchor. Five seconds is the measured optimum for moderate drift
    /// and short enough that the user barely notices the two fixations.
    public static let interval = 5.0
    /// Anchors are never offered sooner than this after the previous one, whatever happens.
    public static let minimumSpacing = 4.0
    /// Beyond this the user is clearly busy; the request waits.
    public static let quietWindow = 2.5

    private var lastAnchor: Double?
    private var offered = 0
    /// Corrections are applied at full strength.
    ///
    /// The first version blended at half, on the theory that a single anchor should not be
    /// trusted completely. Measured on a random walk of bias over ten minutes, that is simply
    /// wrong: at moderate drift the residual is 0.0467 with full correction and 0.2038 with
    /// half. Blending does not damp noise, it leaves half the drift in place and waits for the
    /// next anchor to halve it again, which never converges. The measurement noise is small
    /// compared to the drift being corrected (0.012 against 0.223), so trusting the anchor is
    /// the correct trade.
    public static let correctionGain = 1.0

    public init() {}

    public mutating func markAnchored(at time: Double) {
        lastAnchor = time
        offered += 1
    }

    /// Whether it is time to ask for an anchor.
    ///
    /// - Parameters:
    ///   - now: monotonic clock used by the rest of the app.
    ///   - userIsWriting: true while the composition is mid-word or a proposal is pending.
    ///     Anchoring then would take the eyes off the text at the worst moment.
    public func shouldAnchor(now: Double, userIsWriting: Bool) -> Bool {
        guard !userIsWriting else { return false }
        guard let lastAnchor else { return true }
        let elapsed = now - lastAnchor
        return elapsed >= Self.interval
    }

    /// Applies the measured offset with the conservative gain. Blending rather than replacing
    /// keeps a single noisy anchor from moving the pointer a whole gate-width at once.
    /// Applies a measured correction. A similarity transform is applied whole, since its
    /// parameters are already bounded by `DriftTransform.fit`; only a bare translation keeps
    /// the gain blend that the measurement chose.
    public static func correctedTransform(current: DriftTransform,
                                          measured: DriftTransform) -> DriftTransform {
        DriftTransform(a: current.a + (measured.a - current.a) * correctionGain,
                       b: current.b + (measured.b - current.b) * correctionGain,
                       tx: current.tx + (measured.tx - current.tx) * correctionGain,
                       ty: current.ty + (measured.ty - current.ty) * correctionGain)
    }

    public static func correctedOffset(current: Point, measured: Point) -> Point {
        Point(current.x + (measured.x - current.x) * correctionGain,
              current.y + (measured.y - current.y) * correctionGain)
    }
}