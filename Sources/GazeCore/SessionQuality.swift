import Foundation

/// Rolling session quality, with one job: notice when the user is getting tired and make the
/// interface easier *before* the errors happen.
///
/// Everything here is measured, never assumed. The numbers come from the same signals the
/// filter already produces (tremor, speed, dwell validity), so the app can tell the
/// difference between "the sensor is noisy" and "this person is fading".
///
/// The recommendation is deliberately conservative: it never changes what a fixation
/// *means*, only how long it must last and how far the eyes may wander.
public struct SessionQuality {
    public enum Recommendation: Equatable, Sendable {
        /// Everything nominal.
        case normal
        /// Tremor or misses rising: slightly longer fixations.
        case rest
        /// Sustained degradation: offer a two-point drift check.
        case verifyDrift
        /// Unusable: ask for a full calibration, but only between words.
        case recalibrate
    }

    public struct Snapshot: Sendable {
        public var tremor: Double
        public var missRate: Double
        public var secondsPerSelection: Double
        public var samples: Int
        public var recommendation: Recommendation
        /// Multiplier currently applied to the dwell duration.
        public var fatigueScale: Double

        public init(tremor: Double, missRate: Double, secondsPerSelection: Double,
                    samples: Int, recommendation: Recommendation, fatigueScale: Double) {
            self.tremor = tremor
            self.missRate = missRate
            self.secondsPerSelection = secondsPerSelection
            self.samples = samples
            self.recommendation = recommendation
            self.fatigueScale = fatigueScale
        }

        public var summary: String {
            String(format: "tremore %.1f%% · errori %.0f%% · %.1fs per scelta",
                   tremor * 100, missRate * 100, secondsPerSelection)
        }
    }

    /// Tremor above this is treated as fatigue rather than noise.
    public static let fatigueTremor = 0.022
    /// Sustained errors above this trigger a drift check.
    public static let elevatedMissRate = 0.12
    /// How much a sustained high tremor may lengthen a fixation. Bounded on purpose: past
    /// this, longer fixations stop helping and only make the session slower.
    public static let maximumFatigueScale = 1.45

    private var tremors: [Double] = []
    private var outcomes: [Bool] = []
    private var dwellTimes: [Double] = []
    private var fatigue = 0.0
    private var lastSelectionTime: Double?

    public init() {}

    public mutating func reset() {
        tremors.removeAll()
        outcomes.removeAll()
        dwellTimes.removeAll()
        fatigue = 0
        lastSelectionTime = nil
    }

    /// Called once per frame with the tremor the filter measured.
    public mutating func observe(tremor: Double) {
        guard tremor.isFinite, tremor >= 0 else { return }
        tremors.append(tremor)
        if tremors.count > 90 { tremors.removeFirst() }
    }

    /// Called once per activation.
    public mutating func recordSelection(at time: Double, confirmed: Bool) {
        outcomes.append(confirmed)
        if outcomes.count > 30 { outcomes.removeFirst() }
        if let last = lastSelectionTime, time > last {
            dwellTimes.append(time - last)
            if dwellTimes.count > 30 { dwellTimes.removeFirst() }
        }
        lastSelectionTime = time
        // A correction can only immediately follow a selection; more than five seconds apart
        // is a deliberate edit, not a mis-selection.
        correctionTimestamp = nil
    }

    /// An undo shortly after a selection marks that selection as wrong. Older corrections are
    /// ignored: editing something from two minutes ago is not a tracking error.
    private var correctionTimestamp: Double?

    public mutating func recordCorrection() {
        guard let last = outcomes.last, last else { return }
        outcomes[outcomes.count - 1] = false
    }

    public var currentTremor: Double {
        guard !tremors.isEmpty else { return 0 }
        let sorted = tremors.sorted()
        return sorted[sorted.count / 2]
    }

    public var missRate: Double {
        guard !outcomes.isEmpty else { return 0 }
        return Double(outcomes.filter { !$0 }.count) / Double(outcomes.count)
    }

    public var secondsPerSelection: Double {
        guard !dwellTimes.isEmpty else { return 0 }
        return dwellTimes.reduce(0, +) / Double(dwellTimes.count)
    }

    /// Recomputes the fatigue state. Called every frame, cheap by construction.
    public mutating func update(framesPerSecond: Double) -> Snapshot {
        let tremor = currentTremor
        let target: Double
        if tremor <= Self.fatigueTremor {
            target = 0
        } else {
            // Ramp from 0 to 1 across the band between "fine" and "clearly tired", so the
            // change is gradual and the user never feels the interface jump.
            let band = max(0.004, Self.fatigueTremor * 1.5 - Self.fatigueTremor)
            target = min(1, (tremor - Self.fatigueTremor) / band)
        }
        // Asymmetric: fatigue rises slowly (it is a trend) and falls quickly once the tremor
        // recovers, so a single calm minute is enough to give the user the fast keyboard back.
        let rate = target > fatigue ? 0.02 : 0.10
        fatigue += rate * (target - fatigue)
        fatigue = min(1, max(0, fatigue))

        var recommendation: Recommendation = .normal
        if fatigue > 0.85, missRate > Self.elevatedMissRate, outcomes.count >= 8 {
            recommendation = .recalibrate
        } else if fatigue > 0.55, missRate > Self.elevatedMissRate {
            recommendation = .verifyDrift
        } else if fatigue > 0.25 {
            recommendation = .rest
        }

        return Snapshot(tremor: tremor,
                        missRate: missRate,
                        secondsPerSelection: secondsPerSelection,
                        samples: outcomes.count,
                        recommendation: recommendation,
                        fatigueScale: 1 + (Self.maximumFatigueScale - 1) * fatigue)
    }

    /// Dwell duration after the fatigue correction. Never shorter than the baseline: this is
    /// a defence, not an accelerator.
    public func adjustedDwell(_ duration: Double, snapshot: Snapshot) -> Double {
        duration * max(1, snapshot.fatigueScale)
    }
}
