import Foundation
import GazeCore

/// Persists validated calibrations locally so the model improves/persists across launches
/// and invalidates automatically when the algorithm version changes.
struct SavedCalibration: Codable {
    /// 10: independent final verification and persisted gain.
    /// 9: the eye columns are stored in an orthogonalised basis (mean/difference instead of
    /// left/right). The numbers in an older file *look* valid but mean something else: applying
    /// them would silently predict the wrong place, so the whole profile is refused.
    // v11: centered gain and extractor configuration fingerprint.
    static let currentAlgorithmVersion = 11
    let algorithmVersion: Int
    let calibration: Calibration
    let baseline: [Double]
    let layoutRaw: String
    let precision: String
    let savedAt: Date
    /// Optional so a v8 file written before the field existed still decodes; absent means the
    /// linear mapping only, which is a valid state (the field can be refused).
    var residualField: ResidualSurface?
    var pursuitGainFactor: Double?
    var trainingRMSE: Double?
    var extractorFingerprint: String?

    var layout: CalibrationQuality.Layout {
        switch layoutRaw {
        case "compact": return .compact
        case "spacious": return .spacious
        default: return .unavailable
        }
    }

    init(calibration: Calibration, baseline: [Double], layout: CalibrationQuality.Layout,
         precision: String, residualField: ResidualSurface? = nil,
         pursuitGainFactor: Double? = nil, trainingRMSE: Double? = nil,
         extractorFingerprint: String? = nil) {
        self.algorithmVersion = Self.currentAlgorithmVersion
        self.calibration = calibration
        self.baseline = baseline
        self.residualField = residualField
        self.pursuitGainFactor = pursuitGainFactor
        self.trainingRMSE = trainingRMSE
        self.extractorFingerprint = extractorFingerprint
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

        /// Older files that are still compatible, newest first. `loadResult` tries them in
        /// order, so a v7 profile keeps working until the next full calibration writes a v8.
        var legacyFilenames: [String] {
            let suffix = self == .vision ? "" : "-mediapipe"
            return [10, 9].map { "calibration\(suffix)-v\($0).json" }
        }
    }

    private static func storeURL(for profile: Profile) -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Sguardo", isDirectory: true)
            .appendingPathComponent(profile.filename)
    }

    /// Versions whose profile is still *valid* for this build.
    ///
    /// Version 8 added an optional second mapping stage. The linear fit, the feature layout and
    /// the pose guard are unchanged, so a v7 profile predicts exactly what it predicted before:
    /// refusing it would force eighty seconds of calibration to gain nothing. What a v7 profile
    /// lacks is the second stage, which is built on the next full calibration.
    static let compatibleVersions: Set<Int> = [11]

    enum LoadFailure: Error, Equatable {
        /// Nothing on disk for this tracker.
        case missing
        /// Written by an older algorithm; not compatible by design.
        case oldVersion(Int)
        /// Decoded but fails a sanity check.
        case corrupt
        case unreadable
        case configurationChanged
    }

    /// Same validation as `load`, but the reason is returned instead of swallowed, so the
    /// UI can explain "saved calibration is from an older version" instead of silently
    /// restarting a full calibration with no message.
    static func loadResult(_ profile: Profile, expectedFingerprint: String? = nil) -> Result<SavedCalibration, LoadFailure> {
        // Only a *missing* current file is worth falling back from. A corrupt one is a real
        // problem the user should be told about, not papered over with an older profile that
        // may describe the same geometry and may not.
        let current = loadOne(filename: profile.filename, expectedFingerprint: expectedFingerprint)
        if !current.isMissing {
            return current
        }

        // A compatible older profile is better than forcing eighty seconds of calibration for
        // a stage that is optional. It is promoted on read, so this path is walked once.
        var sawOldVersion: Int?
        for legacy in profile.legacyFilenames {
            switch loadOne(filename: legacy, expectedFingerprint: expectedFingerprint) {
            case .success(let saved):
                save(saved, for: profile)
                return .success(saved)
            case .failure(.oldVersion(let version)):
                sawOldVersion = version
            case .failure(.unreadable):
                return .failure(.unreadable)
            case .failure(.configurationChanged):
                return .failure(.configurationChanged)
            case .failure(.corrupt), .failure(.missing):
                continue
            }
        }
        if let sawOldVersion { return .failure(.oldVersion(sawOldVersion)) }
        return .failure(.missing)
    }

    /// Loads and validates one file by name.
    ///
    /// `nil` never happens in practice; the optional keeps the caller honest about the one
    /// case that matters ("there is no file"), which is different from "there is a bad file".
    private static func loadOne(filename: String, expectedFingerprint: String?) -> Result<SavedCalibration, LoadFailure> {
        guard let directory else { return .failure(.missing) }
        let url = directory.appendingPathComponent(filename)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                return .failure(.missing)
            }
            return .failure(.unreadable)
        }
        guard let saved = try? JSONDecoder().decode(SavedCalibration.self, from: data) else {
            return .failure(.corrupt)
        }
        guard compatibleVersions.contains(saved.algorithmVersion) else {
            return .failure(.oldVersion(saved.algorithmVersion))
        }
        if let expectedFingerprint, saved.extractorFingerprint != expectedFingerprint { return .failure(.configurationChanged) }
        guard saved.layout != .unavailable,
              (0.75...1.35).contains(saved.pursuitGainFactor ?? 1),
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

    static func load(_ profile: Profile, expectedFingerprint: String? = nil) -> SavedCalibration? {
        if case .success(let saved) = loadResult(profile, expectedFingerprint: expectedFingerprint) { return saved }
        return nil
    }

    @discardableResult
    static func save(_ saved: SavedCalibration, for profile: Profile) -> Bool {
        guard let url = storeURL(for: profile) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(saved)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            DiagnosticLog.shared.failure(.calibration, "profile_save_failed", error)
            return false
        }
    }

    static func clear(_ profile: Profile) {
        guard let url = storeURL(for: profile) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

private extension Result where Failure == CalibrationStore.LoadFailure {
    /// True only for the "there is no file" case.
    var isMissing: Bool {
        if case .failure(.missing) = self { return true }
        return false
    }
}
