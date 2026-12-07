import Foundation
import GazeCore

/// Persists validated calibrations locally so the model improves/persists across launches
/// and invalidates automatically when the algorithm version changes.
struct SavedCalibration: Codable {
    /// 7: the feature layout gained the eyelid opening. Existing profiles are refused whole
    /// rather than read with the wrong number of columns, which would silently mispredict.
    static let currentAlgorithmVersion = 7

    let algorithmVersion: Int
    let calibration: Calibration
    let baseline: [Double]
    let layoutRaw: String
    let precision: String
    let savedAt: Date

    var layout: CalibrationQuality.Layout {
        switch layoutRaw {
        case "compact": return .compact
        case "spacious": return .spacious
        default: return .unavailable
        }
    }

    init(calibration: Calibration, baseline: [Double], layout: CalibrationQuality.Layout, precision: String) {
        self.algorithmVersion = Self.currentAlgorithmVersion
        self.calibration = calibration
        self.baseline = baseline
        switch layout {
        case .compact: self.layoutRaw = "compact"
        case .spacious: self.layoutRaw = "spacious"
        case .unavailable: self.layoutRaw = "unavailable"
        }
        self.precision = precision
        self.savedAt = Date()
    }
}

@MainActor enum CalibrationStore {
    enum Profile {
        case vision, mediaPipe

        var filename: String {
            let suffix = self == .vision ? "" : "-mediapipe"
            return "calibration\(suffix)-v\(SavedCalibration.currentAlgorithmVersion).json"
        }
    }

    private static func storeURL(for profile: Profile) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Sguardo", isDirectory: true)
            .appendingPathComponent(profile.filename)
    }

    enum LoadFailure: Error, Equatable {
        /// Nothing on disk for this tracker.
        case missing
        /// Written by an older algorithm; not compatible by design.
        case oldVersion(Int)
        /// Decoded but fails a sanity check.
        case corrupt
    }

    /// Same validation as `load`, but the reason is returned instead of swallowed, so the
    /// UI can explain "saved calibration is from an older version" instead of silently
    /// restarting a full calibration with no message.
    static func loadResult(_ profile: Profile) -> Result<SavedCalibration, LoadFailure> {
        guard let url = storeURL(for: profile),
              let data = try? Data(contentsOf: url) else { return .failure(.missing) }
        guard let saved = try? JSONDecoder().decode(SavedCalibration.self, from: data) else {
            return .failure(.corrupt)
        }
        guard saved.algorithmVersion == SavedCalibration.currentAlgorithmVersion else {
            return .failure(.oldVersion(saved.algorithmVersion))
        }
        guard saved.layout != .unavailable,
              saved.calibration.error.isFinite, (0..<0.20).contains(saved.calibration.error),
              saved.baseline.count == FeatureLayout.count,
              saved.calibration.wx.count == FeatureLayout.count,
              saved.calibration.wy.count == FeatureLayout.count,
              saved.baseline.allSatisfy(\.isFinite),
              saved.calibration.wx.allSatisfy(\.isFinite),
              saved.calibration.wy.allSatisfy(\.isFinite) else {
            return .failure(.corrupt)
        }
        return .success(saved)
    }

    private static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Sguardo", isDirectory: true)
    }

    /// Removes every saved calibration, including files written by older algorithm
    /// versions. Those were previously invisible and impossible to delete from the app.
    /// Files are moved to a timestamped backup inside the same folder, never destroyed.
    @discardableResult
    static func clearAll(keepingCurrentVersion: Bool = false) -> Int {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return 0 }
        let current = [Profile.vision.filename, Profile.mediaPipe.filename]
        var moved = 0
        for file in files where file.hasPrefix("calibration") && file.hasSuffix(".json") {
            if keepingCurrentVersion, current.contains(file) { continue }
            let url = directory.appendingPathComponent(file)
            let backup = directory.appendingPathComponent("removed-\(Int(Date().timeIntervalSince1970))-\(file)")
            if (try? FileManager.default.moveItem(at: url, to: backup)) != nil { moved += 1 }
        }
        return moved
    }

    /// Counts salvaged-but-incompatible files, without touching them.
    static func staleFileCount() -> Int {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return 0 }
        let current = [Profile.vision.filename, Profile.mediaPipe.filename]
        return files.filter { $0.hasPrefix("calibration") && $0.hasSuffix(".json")
            && !current.contains($0) }.count
    }

    static func load(_ profile: Profile) -> SavedCalibration? {
        if case .success(let saved) = loadResult(profile) { return saved }
        return nil
    }

    static func save(_ saved: SavedCalibration, for profile: Profile) {
        guard let url = storeURL(for: profile) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func clear(_ profile: Profile) {
        guard let url = storeURL(for: profile) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
