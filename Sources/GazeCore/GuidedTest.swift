import Foundation

/// The guided test: one session, one verdict, numbers you can compare.
///
/// Duration is derived from the phases, not asserted: the static phase is targets x (settle +
/// hold), pursuit is the sweeps plus their pauses, reading and writing are open-ended. With
/// the current constants it is about 90 seconds before the user writes, which is where the
/// "90 seconds" name came from; the reported duration is computed so it cannot drift from the
/// truth.
///
/// Why this exists. Every improvement so far has been measured on synthetic users or on
/// foreign video, because there was no way to measure *this* person on *this* Mac in a way
/// that is repeatable. The audit asked for exactly this: a protocol where the same machine,
/// the same posture and the same session can be re-run after a change and compared.
///
/// The structure is deliberate:
/// - **Static phase.** Folds of fixed targets, one of them never used in the fit. This measures
///   accuracy and the size of the error the user actually sees when still.
/// - **Pursuit phase.** Left to right and back, then a diagonal in both directions. A single
///   pass at constant speed confuses spatial error with latency, and a frozen tracker passes
///   it. Two directions plus a reversal separate the two, and a stationary series is rejected.
/// - **Reading phase.** The user reads text in the neutral strip without selecting. This is the
///   Midas-touch test: any activation here is a false positive, and it is counted.
/// - **Writing phase.** A short phrase is composed with the real keyboard. Time and actions per
///   character are recorded, so "faster" becomes a number.
///
/// The report is numeric only. It never contains text the user composed, never a screenshot,
/// and it is exported only when the user asks.
public struct GuidedTest {

    // MARK: - Phases

    public enum Phase: String, CaseIterable, Sendable {
        case staticAccuracy
        case pursuit
        case reading
        case writing

        public var title: String {
            switch self {
            case .staticAccuracy: return "Punti fissi"
            case .pursuit: return "Inseguimento"
            case .reading: return "Lettura"
            case .writing: return "Scrittura"
            }
        }

        public var instruction: String {
            switch self {
            case .staticAccuracy: return "Guarda ogni punto senza muovere la testa"
            case .pursuit: return "Segui il punto con gli occhi, senza anticiparlo"
            case .reading: return "Leggi il testo in alto e non guardare mai i tasti"
            case .writing: return "Scrivi la frase proposta con la tastiera a gruppi"
            }
        }

        /// Seconds this phase is meant to take. `totalNominalSeconds` sums them, so the number
        /// shown to the user is always derived rather than typed twice.
        public var nominalDuration: Double {
            switch self {
            case .staticAccuracy: return 24
            case .pursuit: return 20
            case .reading: return 16
            case .writing: return 30
            }
        }
    }

    /// Targets for the static phase: the **centres of the calibration cells**, not points near
    /// the lattice.
    ///
    /// This matters more now that the grid is 7x7. Measured against that grid, the previous
    /// targets sat 0.007 to 0.060 from the nearest calibration point, while the worst case for
    /// interpolation — the middle of a cell — is 0.079. So the test was sampling the easy
    /// places and reporting a number better than what the user experiences between keys.
    ///
    /// Every target here is exactly at the midpoint between four calibration points, which is
    /// where a linear model is weakest. A pass here means something; a pass on the lattice
    /// would only confirm the fit.
    public static let staticTargets: [Point] = {
        // Cell centres of the 7x7 lattice used by CalibrationQuality.calibrationGrid.
        func centre(row: Int, column: Int) -> Point {
            Point(0.15 + 0.70 / 6 * (Double(column) + 0.5),
                  0.20 + 0.64 / 6 * (Double(row) + 0.5))
        }
        return [
            centre(row: 0, column: 0), centre(row: 0, column: 2), centre(row: 0, column: 5),
            centre(row: 2, column: 0), centre(row: 2, column: 5),
            centre(row: 4, column: 0), centre(row: 4, column: 5)
        ]
    }()
    /// Total time of the three timed phases, derived from their constants.
    public static var totalNominalSeconds: Double {
        let staticTime = Double(staticTargets.count) * (staticSettle + staticHold)
        let pursuitTime = pursuitSweeps.reduce(0) { $0 + $1.duration + pursuitPause }
        return staticTime + pursuitTime + Phase.reading.nominalDuration
    }

    public static let staticSettle = 0.8
    public static let staticHold = 1.4

    /// Pursuit geometry: out, back, then a diagonal in both directions. The reversal is what
    /// allows latency and bias to be separated.
    public struct PursuitSweep: Sendable {
        public let from: Point
        public let to: Point
        public let duration: Double
    }
    public static let pursuitSweeps: [PursuitSweep] = [
        PursuitSweep(from: Point(0.15, 0.55), to: Point(0.85, 0.55), duration: 2.0),
        PursuitSweep(from: Point(0.85, 0.55), to: Point(0.15, 0.55), duration: 2.0),
        PursuitSweep(from: Point(0.20, 0.35), to: Point(0.80, 0.75), duration: 2.4),
        PursuitSweep(from: Point(0.80, 0.75), to: Point(0.20, 0.35), duration: 2.4)
    ]
    public static let pursuitPause = 0.7

    /// The phrase used in the writing phase. Short, no proper nouns, no punctuation traps.
    public static let writingPhrase = "ho sete grazie"

    // MARK: - Samples

    public struct StaticSample: Sendable {
        public var target: Point
        public var reported: [Point]
        public init(target: Point, reported: [Point]) {
            self.target = target; self.reported = reported
        }
    }

    public struct PursuitSample: Sendable {
        public var phase: Int
        public var target: Point
        public var reported: Point
        public var time: Double
        public init(phase: Int, target: Point, reported: Point, time: Double) {
            self.phase = phase; self.target = target; self.reported = reported; self.time = time
        }
    }

    // MARK: - Report

    public struct Report: Codable, Sendable {
        public struct StaticResult: Codable, Sendable {
            public var meanError: Double
            public var worstError: Double
            public var jitter: Double
            public var validFractions: Double
        }

        public struct PursuitResult: Codable, Sendable {
            public var lagMilliseconds: Double
            public var residual: Double
            public var followed: Bool
            public var perSweepResidual: [Double]
        }

        public var staticResult: StaticResult
        public var pursuitResult: PursuitResult
        public var falseActivations: Int
        public var readingSeconds: Double
        /// Characters composed and actions taken. The ratio is the real cost of a letter.
        public var charactersWritten: Int
        public var actionsPerCharacter: Double
        public var secondsPerCharacter: Double
        public var untouched: Bool
        public var buildVersion: String
        public var tracker: String
        public var layout: String
        public var capturedAt: Date

        /// One line a person can act on, and one sentence of what to try.
        public var verdict: String {
            if !pursuitResult.followed {
                return "Lo sguardo non ha seguito il bersaglio: il segnale è troppo instabile per giudicare."
            }
            if staticResult.worstError > 0.12 {
                return "Errore alto in almeno un punto: conviene ricalibrare con più luce."
            }
            if falseActivations > 0 {
                return "\(falseActivations) attivazioni durante la lettura: la zona neutra va allargata."
            }
            if pursuitResult.lagMilliseconds > 100 {
                return "Ritardo alto (\(Int(pursuitResult.lagMilliseconds)) ms): chiudi le altre app che usano la webcam."
            }
            return "Prova superata. Errore medio \(String(format: "%.1f%%", staticResult.meanError * 100)), ritardo \(Int(pursuitResult.lagMilliseconds)) ms."
        }

        /// Numeric CSV for comparing two runs. No text, no coordinates of the user's face.
        public var csv: String {
            """
            build,tracker,layout,mean_error,worst_error,jitter,lag_ms,residual,false_activations,actions_per_char,seconds_per_char
            \(buildVersion),\(tracker),\(layout),\(staticResult.meanError),\(staticResult.worstError),\(staticResult.jitter),\(pursuitResult.lagMilliseconds),\(pursuitResult.residual),\(falseActivations),\(actionsPerCharacter),\(secondsPerCharacter)
            """
        }
    }

    // MARK: - Evaluation

    public static func evaluate(staticSamples: [StaticSample],
                                pursuitSamples: [PursuitSample],
                                falseActivations: Int,
                                readingSeconds: Double,
                                charactersWritten: Int,
                                actions: Int,
                                writingSeconds: Double,
                                buildVersion: String,
                                tracker: String,
                                layout: String) -> Report {
        // Static: mean per target, then mean and worst of those means. A single bad target must
        // show up as a bad *worst*, not be averaged away.
        var errors: [Double] = []
        var jitters: [Double] = []
        var validFractions: [Double] = []
        for sample in staticSamples {
            guard !sample.reported.isEmpty else {
                validFractions.append(0)
                continue
            }
            let count = Double(sample.reported.count)
            let mean = Point(sample.reported.map { $0.x }.reduce(0, +) / count,
                             sample.reported.map { $0.y }.reduce(0, +) / count)
            errors.append(mean.distance(sample.target))
            jitters.append(sqrt(sample.reported.reduce(0) { $0 + pow($1.distance(mean), 2) } / count))
            validFractions.append(1)
        }
        let meanError = errors.isEmpty ? 1 : errors.reduce(0, +) / Double(errors.count)
        let worstError = errors.max() ?? 1

        // Pursuit: a single latency estimate over all sweeps, plus per-sweep residuals so a
        // single good sweep cannot hide three bad ones.
        var perSweep: [Double] = []
        for index in 0..<pursuitSweeps.count {
            let series = pursuitSamples.filter { $0.phase == index }
            perSweep.append(residual(for: series, sweep: pursuitSweeps[index]))
        }
        let lag = estimateLag(pursuitSamples)
        let followed = followedMotion(pursuitSamples)

        return Report(
            staticResult: .init(meanError: meanError,
                                worstError: worstError,
                                jitter: jitters.isEmpty ? 1 : jitters.reduce(0, +) / Double(jitters.count),
                                validFractions: validFractions.isEmpty ? 0 : validFractions.reduce(0, +) / Double(validFractions.count)),
            pursuitResult: .init(lagMilliseconds: lag * 1000,
                                 residual: perSweep.isEmpty ? 1 : perSweep.reduce(0, +) / Double(perSweep.count),
                                 followed: followed,
                                 perSweepResidual: perSweep),
            falseActivations: falseActivations,
            readingSeconds: readingSeconds,
            charactersWritten: charactersWritten,
            actionsPerCharacter: charactersWritten > 0 ? Double(actions) / Double(charactersWritten) : 0,
            secondsPerCharacter: charactersWritten > 0 ? writingSeconds / Double(charactersWritten) : 0,
            untouched: false,
            buildVersion: buildVersion,
            tracker: tracker,
            layout: layout,
            capturedAt: Date())
    }

    /// Latency from a coarse search over the shifts, as in `MotionCheck`, but across all sweeps.
    static func estimateLag(_ samples: [PursuitSample]) -> Double {
        guard samples.count >= 30 else { return 0 }
        var best = (lag: 0.0, score: Double.infinity)
        for step in 0...(200 / 5) {
            let lag = Double(step) * 0.005
            var total = 0.0
            var count = 0
            for sample in samples {
                guard let expected = expectedPosition(sample: sample, shiftedBy: lag) else { continue }
                total += pow(sample.reported.x - expected.x, 2) + pow(sample.reported.y - expected.y, 2)
                count += 1
            }
            guard count > 0 else { continue }
            let score = total / Double(count)
            if score < best.score { best = (lag, score) }
        }
        return best.lag
    }

    /// Where the dot was `lag` seconds before the sample, on the sweep that sample belongs to.
    static func expectedPosition(sample: PursuitSample, shiftedBy lag: Double) -> Point? {
        guard pursuitSweeps.indices.contains(sample.phase) else { return nil }
        let sweep = pursuitSweeps[sample.phase]
        let series = sample.time
        // The sweep's own clock: we do not know its start here, so the caller stores time as
        // "seconds since the sweep began". That keeps the estimate independent of the session.
        let progress = min(1, max(0, (series - lag) / sweep.duration))
        return Point(sweep.from.x + (sweep.to.x - sweep.from.x) * progress,
                     sweep.from.y + (sweep.to.y - sweep.from.y) * progress)
    }

    /// A frozen estimate must not pass. Same rule as `MotionCheck`: the reported gaze has to
    /// travel a meaningful fraction of the target's own travel.
    static func followedMotion(_ samples: [PursuitSample]) -> Bool {
        let reported = samples.map { $0.reported.x }
        let targets = samples.map { $0.target.x }
        guard let rMin = reported.min(), let rMax = reported.max(),
              let tMin = targets.min(), let tMax = targets.max() else { return false }
        let targetSpan = tMax - tMin
        guard targetSpan > 0.2 else { return false }
        return (rMax - rMin) > targetSpan * 0.25
    }

    static func residual(for series: [PursuitSample], sweep: PursuitSweep) -> Double {
        guard !series.isEmpty else { return 1 }
        let total = series.reduce(0.0) { accumulator, sample in
            let progress = min(1, max(0, sample.time / sweep.duration))
            let expected = Point(sweep.from.x + (sweep.to.x - sweep.from.x) * progress,
                                 sweep.from.y + (sweep.to.y - sweep.from.y) * progress)
            return accumulator + pow(sample.reported.x - expected.x, 2) + pow(sample.reported.y - expected.y, 2)
        }
        return sqrt(total / Double(series.count))
    }
}