import Foundation

/// What the app learns about *this* person, and nothing else.
///
/// The rule from the roadmap is blunt: no frames, no landmarks, no composed text. This type is
/// the entire learning surface, so it is deliberately small enough to read in one screen and
/// audit by eye. If a value is not here, the app does not remember it.
///
/// It is also versioned: a future change to what is learned invalidates the file instead of
/// silently misreading it, the same way `SavedCalibration` does.
public struct PersonalModel: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    /// Range of tremor this person actually shows at rest, measured over real sessions.
    /// Used to scale the fatigue detection instead of applying one threshold to everybody.
    public struct TremorBand: Codable, Equatable, Sendable {
        public var calm: Double
        public var tired: Double
        public var samples: Int

        public init(calm: Double = 0.012, tired: Double = 0.030, samples: Int = 0) {
            self.calm = calm; self.tired = tired; self.samples = samples
        }
    }

    /// A dwell duration this person converges to. Bounded on both ends: learning must never
    /// make a fixation so short that it misfires, nor so long that typing stops.
    public struct DwellBand: Codable, Equatable, Sendable {
        public var preferred: Double
        public var samples: Int

        public init(preferred: Double = 0.72, samples: Int = 0) {
            self.preferred = preferred; self.samples = samples
        }
    }

    public var version: Int
    public var tremor: TremorBand
    public var dwell: DwellBand
    /// Words this person uses that are not in the shipped lexicon. Local words only.
    public var learnedWords: [String]
    /// Systematic translation the drift checks kept agreeing on, as a running mean.
    /// Stored as two plain numbers so the file stays readable without the app's types.
    public var driftBias: Point
    public var driftSamples: Int
    public var updatedAt: Date

    public init(version: Int = PersonalModel.currentVersion,
                tremor: TremorBand = TremorBand(),
                dwell: DwellBand = DwellBand(),
                learnedWords: [String] = [],
                driftBias: Point = Point(0, 0),
                driftSamples: Int = 0,
                updatedAt: Date = Date()) {
        self.version = version
        self.tremor = tremor
        self.dwell = dwell
        self.learnedWords = learnedWords
        self.driftBias = driftBias
        self.driftSamples = driftSamples
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case version, tremor, dwell, learnedWords, driftX, driftY, driftSamples, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        tremor = try c.decode(TremorBand.self, forKey: .tremor)
        dwell = try c.decode(DwellBand.self, forKey: .dwell)
        learnedWords = try c.decode([String].self, forKey: .learnedWords)
        driftBias = Point(try c.decode(Double.self, forKey: .driftX),
                          try c.decode(Double.self, forKey: .driftY))
        driftSamples = try c.decode(Int.self, forKey: .driftSamples)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(tremor, forKey: .tremor)
        try c.encode(dwell, forKey: .dwell)
        try c.encode(learnedWords, forKey: .learnedWords)
        try c.encode(driftBias.x, forKey: .driftX)
        try c.encode(driftBias.y, forKey: .driftY)
        try c.encode(driftSamples, forKey: .driftSamples)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    /// Hard caps. A personal model that grows without bound is a privacy problem and a
    /// performance problem; both are avoided by refusing to store more than this.
    public static let maximumWords = 200
    public static let maximumDriftSamples = 50
    /// Learning never moves the fixation more than this from the calibrated value.
    public static let dwellBounds = 0.55...1.10

    /// Whether the file can be trusted. Anything else is ignored and replaced.
    public var isUsable: Bool {
        version == Self.currentVersion
            && tremor.calm.isFinite && tremor.tired.isFinite
            && tremor.calm > 0 && tremor.tired > tremor.calm
            && dwell.preferred.isFinite && Self.dwellBounds.contains(dwell.preferred)
            && learnedWords.allSatisfy { word in
                !word.isEmpty && word.count <= 24
                    && word.allSatisfy { $0.isLetter || $0 == "'" || $0 == "-" }
            }
            && driftBias.x.isFinite && driftBias.y.isFinite
            && abs(driftBias.x) <= 0.15 && abs(driftBias.y) <= 0.15
    }

    /// Records a calm tremor observation. Uses a slow exponential mean so a bad minute does
    /// not rewrite the person's baseline.
    public mutating func observeTremor(calm value: Double) {
        guard value.isFinite, value > 0, value < 0.2 else { return }
        let weight = 0.02
        tremor.calm += weight * (value - tremor.calm)
        tremor.samples += 1
        // Keep the tired band a fixed ratio above calm rather than learning it separately:
        // one number the user cannot accidentally corrupt into an inverted range.
        tremor.tired = max(tremor.calm * 1.6, tremor.calm + 0.012)
    }

    /// Records how long a successful fixation actually took.
    public mutating func observeDwell(_ duration: Double) {
        guard duration.isFinite, duration > 0.2, duration < 2.5 else { return }
        let weight = 0.03
        let target = dwell.preferred + weight * (duration - dwell.preferred)
        dwell.preferred = min(Self.dwellBounds.upperBound,
                              max(Self.dwellBounds.lowerBound, target))
        dwell.samples += 1
    }

    /// Adds a word the user actually chose from the literal keyboard. Bounded and deduplicated.
    public mutating func learn(word: String) {
        let cleaned = word.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 2, cleaned.count <= 24,
              cleaned.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }),
              !learnedWords.contains(cleaned),
              !Lexicon.words.contains(cleaned) else { return }
        learnedWords.append(cleaned)
        if learnedWords.count > Self.maximumWords {
            learnedWords.removeFirst(learnedWords.count - Self.maximumWords)
        }
    }

    public mutating func recordDrift(_ offset: Point) {
        guard offset.x.isFinite, offset.y.isFinite,
              abs(offset.x) <= 0.15, abs(offset.y) <= 0.15 else { return }
        let n = Double(min(driftSamples, Self.maximumDriftSamples - 1)) + 1
        driftBias = Point(driftBias.x + (offset.x - driftBias.x) / n,
                          driftBias.y + (offset.y - driftBias.y) / n)
        driftSamples = min(Self.maximumDriftSamples, driftSamples + 1)
    }
}

/// Loading, saving and forgetting. Kept separate so the file format is one place.
public enum PersonalStore {
    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Sguardo", isDirectory: true)
            .appendingPathComponent("personal-v\(PersonalModel.currentVersion).json")
    }

    public static func load() -> PersonalModel {
        guard let url, let data = try? Data(contentsOf: url),
              let model = try? JSONDecoder().decode(PersonalModel.self, from: data),
              model.isUsable else {
            return PersonalModel()
        }
        return model
    }

    public static func save(_ model: PersonalModel) {
        guard let url, model.isUsable else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(model) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// "Forget everything": the promise the roadmap makes must be one call, not a checklist.
    public static func forget() {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    public static var fileURL: URL? { url }
}
