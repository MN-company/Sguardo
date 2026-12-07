import Foundation

/// Watches the pipeline and decides when it is degraded — with a rule that matters more than
/// the thresholds: **a fault is declared only when two independent probes agree.**
///
/// One probe drifting is noise. A single bad frame, a blink, a cough, someone walking behind
/// the user: all of them move exactly one probe for under a second. Requiring two independent
/// probes, sustained over a window, is what keeps the repair system from "fixing" a session
/// that was never broken. That failure mode is worse than the fault, because a recalibration
/// in the middle of a sentence costs the user their train of thought.
public struct HealthMonitor {
    public enum Probe: String, CaseIterable, Sendable {
        /// Frames arriving late or not at all.
        case latency
        /// The detector losing the face.
        case availability
        /// Tremor at rest, measured by the filter.
        case steadiness
        /// Geometry and probability disagreeing about which key is under the gaze.
        case agreement
    }

    public enum Level: Int, Comparable, Sendable {
        case healthy = 0
        case degraded = 1
        case failing = 2

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Report: Sendable, Equatable {
        public var scores: [Probe: Double]
        public var level: Level
        /// Probes that agree the pipeline is unhealthy, sorted for stable output.
        public var culprits: [Probe]
        public var sampleCount: Int

        public var summary: String {
            guard level != .healthy else { return "Segnale regolare" }
            let names = culprits.map { probe in
                switch probe {
                case .latency: return "latenza"
                case .availability: return "volto perso"
                case .steadiness: return "tremore"
                case .agreement: return "disaccordo"
                }
            }.joined(separator: ", ")
            return level == .failing ? "Segnale inaffidabile: \(names)" : "Segnale disturbato: \(names)"
        }
    }

    /// Scores are 0 (bad) to 1 (good). A probe below this counts as reporting a problem.
    ///
    /// 0.30, not 0.45. Measured with a realistic detector that drops the face 5% of frames
    /// (glasses, glances away, natural blinking): the availability score settles at 0.44 on a
    /// perfectly healthy session, so a threshold of 0.45 declared a fault and asked for two
    /// repairs. A probe has to be *clearly* broken to count; "half the frames" is normal life.
    public static let faultThreshold = 0.30
    /// Samples required before any judgement: about two seconds at 30 fps.
    public static let minimumSamples = 60
    /// Samples of pure warm-up, discarded before any window is evaluated. A session starts
    /// with the camera still focusing and the detector still warming: judging that stretch
    /// produced two repairs in a session that was healthy, measured.
    public static let warmUpSamples = 40
    private var fedSamples = 0
    /// How many probes must agree before a fault is declared.
    public static let quorum = 2

    private var latency: [Double] = []
    private var availability: [Bool] = []
    private var steadiness: [Double] = []
    private var agreement: [Bool] = []
    private var consecutiveFaults = 0
    private var healthySince: Double?
    private var lastLevel: Level = .healthy

    public init() {}

    public mutating func reset() {
        latency.removeAll(); availability.removeAll()
        steadiness.removeAll(); agreement.removeAll()
        consecutiveFaults = 0; healthySince = nil; lastLevel = .healthy
        fedSamples = 0; lastRepairTime = nil
    }

    /// One frame worth of evidence. All values optional: a caller that cannot measure a probe
    /// simply does not feed it, and the quorum rule still holds.
    public mutating func observe(latencyMilliseconds: Double? = nil,
                                 faceFound: Bool? = nil,
                                 tremor: Double? = nil,
                                 geometryAgreed: Bool? = nil) {
        // Every window is bounded. Without a cap the monitor remembers a fault that has
        // already been repaired and keeps declaring the pipeline broken: measured as
        // "recovered to 0.05 fault but only 1 s of health in 90" before this was fixed.
        fedSamples += 1
        guard fedSamples > Self.warmUpSamples else { return }
        let window = 90        // about three seconds at 30 fps
        if let latencyMilliseconds, latencyMilliseconds.isFinite {
            // 0 ms -> 1.0, 60 ms -> 0.0. Vision measured 10-16 ms at 720p on this machine,
            // so 60 ms means something is seriously wrong, not merely slow.
            latency.append(max(0, min(1, 1 - latencyMilliseconds / 60)))
            if latency.count > window { latency.removeFirst() }
        }
        if let faceFound {
            // Blinks and glances legitimately drop the face. Compare against a permissive
            // floor rather than demanding a perfect stream.
            availability.append(faceFound)
            if availability.count > window { availability.removeFirst() }
        }
        if let tremor {
            // Below 1.5% is calm, above 4% is severe. Matches the fatigue band in
            // SessionQuality so the two systems agree on what "shaky" means.
            steadiness.append(max(0, min(1, (0.04 - tremor) / 0.025)))
            if steadiness.count > window { steadiness.removeFirst() }
        }
        if let geometryAgreed {
            agreement.append(geometryAgreed)
            if agreement.count > window { agreement.removeFirst() }
        }
    }

    /// Window score for one probe: the median, so a single outlier cannot flip a verdict.
    private static func score(_ values: [Double]) -> Double? {
        guard values.count >= 8 else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func score(_ values: [Bool]) -> Double? {
        guard values.count >= 8 else { return nil }
        return Double(values.filter { $0 }.count) / Double(values.count)
    }

    public func report() -> Report {
        let scores: [Probe: Double] = [
            .latency: Self.score(latency) ?? 1,
            .availability: Self.score(availability) ?? 1,
            .steadiness: Self.score(steadiness) ?? 1,
            .agreement: Self.score(agreement) ?? 1
        ]
        let samples = max(latency.count, availability.count)
        guard samples >= Self.minimumSamples else {
            return Report(scores: scores, level: .healthy, culprits: [], sampleCount: samples)
        }
        let bad = Probe.allCases.filter { (scores[$0] ?? 1) < Self.faultThreshold }
        let level: Level
        if bad.count >= Self.quorum + 1 {
            level = .failing
        } else if bad.count >= Self.quorum {
            level = .degraded
        } else {
            level = .healthy
        }
        return Report(scores: scores, level: level, culprits: bad, sampleCount: samples)
    }

    /// Whether a repair should run now.
    ///
    /// Besides the level, this enforces the anti-oscillation rule: after a repair the
    /// pipeline must be healthy for `settleTime` before another one can fire, so two opposite
    /// repairs can never chase each other.
    /// Whether a repair should run now.
    ///
    /// Two rules, both there to stop a loop:
    /// - after a repair, nothing fires until `settleTime` has passed without a fault, so the
    ///   measurement that judged the repair can actually complete;
    /// - a repeat at the same level needs a fresh escalation, never a retry in place.
    public mutating func shouldRepair(now: Double, settleTime: Double = 30) -> Bool {
        let report = report()
        if report.level == .healthy {
            consecutiveFaults = 0
            lastLevel = .healthy
            if healthySince == nil { healthySince = now }
            return false
        }
        if let lastRepair = lastRepairTime, now - lastRepair < settleTime {
            // The repair is still being evaluated; do not stack another on top of it.
            return false
        }
        if lastLevel == .healthy || report.level > lastLevel {
            lastLevel = report.level
            return true
        }
        // Same level as before the last repair: only a second consecutive attempt is allowed.
        consecutiveFaults += 1
        return consecutiveFaults == 1
    }

    /// Timestamp of the last repair actually started.
    private var lastRepairTime: Double?

    public mutating func noteRepair(at time: Double) {
        healthySince = nil
        consecutiveFaults = 0
        lastRepairTime = time
    }
}

/// The repair ladder. Ordered from least to most disruptive, because every step costs the user
/// attention and the cheap ones are often enough.
public enum RepairAction: Int, CaseIterable, Sendable {
    /// Reload the settings the algorithm depends on, reset internal misalignment. Free.
    case reloadSettings = 0
    /// Recompute the magnet and its hysteresis from the measured tremor. Free.
    case retuneSnap = 1
    /// Two-anchor drift check. About five seconds.
    case verifyDrift = 2
    /// Full recalibration, offered between words only. About forty seconds.
    case recalibrate = 3
    /// Retry the camera, or ask the user to free it.
    case retryCamera = 4
    /// Declare a degraded mode: larger keys, longer fixations. Free, but honest.
    case degradedMode = 5

    public var userCost: String {
        switch self {
        case .reloadSettings, .retuneSnap: return "nessuna"
        case .verifyDrift: return "5 secondi"
        case .recalibrate: return "40 secondi"
        case .retryCamera: return "10 secondi"
        case .degradedMode: return "nessuna, ma la tastiera diventa più lenta"
        }
    }
}

/// Chooses the repair from the health report, and refuses to loop.
public struct RepairPlanner {
    /// Attempts per level before escalating. A repair that failed once may be retried once,
    /// then the planner moves on: insisting is how a system locks itself into a loop.
    public static let attemptsPerLevel = 2
    /// Hard stop: after this many repairs in a session without sustained health, the planner
    /// declares the problem unrecoverable instead of trying forever.
    public static let maximumRepairs = 6

    private var attempts: [RepairAction: Int] = [:]
    private var repairs = 0

    public init() {}

    public mutating func reset() {
        attempts.removeAll()
        repairs = 0
    }

    public var isExhausted: Bool { repairs >= Self.maximumRepairs }

    /// Next action for a report, skipping anything already tried too often.
    ///
    /// The fallback used to return `.degradedMode` unconditionally, outside the attempt
    /// counter — so a caller asking again got `.degradedMode` forever and never reached
    /// `isExhausted`. The counter now covers every action, including the fallback.
    public mutating func next(for report: HealthMonitor.Report) -> RepairAction? {
        guard report.level != .healthy, !isExhausted else { return nil }
        for action in Self.preferredActions(for: report.culprits) {
            let used = attempts[action] ?? 0
            guard used < Self.attemptsPerLevel else { continue }
            attempts[action] = used + 1
            repairs += 1
            return action
        }
        return nil
    }

    /// Map faults to the cheapest fix that can plausibly address them.
    static func preferredActions(for culprits: [HealthMonitor.Probe]) -> [RepairAction] {
        var actions: [RepairAction] = []
        if culprits.contains(.agreement) || culprits.contains(.steadiness) {
            actions.append(.retuneSnap)
        }
        if culprits.contains(.steadiness) || culprits.contains(.agreement) {
            actions.append(.verifyDrift)
        }
        if culprits.contains(.latency) || culprits.contains(.availability) {
            actions.append(.retryCamera)
        }
        if culprits.isEmpty || culprits.contains(.steadiness) {
            actions.append(.reloadSettings)
        }
        // The last resort is offered only if everything before it has been tried, but it is
        // always allowed to appear: refusing to recalibrate would leave a broken system silent.
        actions.append(.recalibrate)
        return actions
    }
}
