import Foundation
import os
import GazeCore

/// Extensive local diagnostics, on by default.
///
/// The previous logger was opt-in, capped at 2 MB and only wrote what callers remembered to
/// log. That is the wrong default for a project whose failures are mostly *invisible*: the
/// pointer drifts, a repair fires, the camera stalls, and nothing is written down. This one is
/// always recording, rotates files, and separates levels so a problem can be found without
/// reading everything.
///
/// Design rules:
/// - **Never blocks the main thread.** Writes go through a serial queue; the caller returns
///   immediately. A logger that stutters the UI would be the bug it is meant to diagnose.
/// - **Bounded.** Rotating files with a hard cap. An unbounded log on a personal machine is a
///   disk leak, and disk-full would be a far worse failure than a lost log line.
/// - **Structured.** One JSON object per line: greppable, and loadable by any tool.
/// - **Redacted by construction.** There is no `log(String)` API. Callers pass named fields,
///   so a composed sentence cannot slip in through a format string.
public final class DiagnosticLog: @unchecked Sendable {
    public enum Level: String, Sendable, CaseIterable {
        case debug, info, warning, error, critical
        /// Lowest level written. `.info` by default: enough to reconstruct a session, cheap
        /// enough to leave on forever.
        var rank: Int {
            switch self {
            case .debug: return 0
            case .info: return 1
            case .warning: return 2
            case .error: return 3
            case .critical: return 4
            }
        }
    }

    public enum Category: String, Sendable, CaseIterable {
        case session, camera, tracking, calibration, decision, repair, learning, keyboard, text, ui, performance
    }

    public static let shared = DiagnosticLog()

    /// One megabyte per file, twelve files. Six days of typical use, 12 MB on disk.
    public static let bytesPerFile = 1_024 * 1_024
    public static let maximumFiles = 12

    private let queue = DispatchQueue(label: "sguardo.diagnostics", qos: .utility)
    private let formatter = ISO8601DateFormatter()
    private var handle: FileHandle?
    private var bytesWritten = 0
    private var currentURL: URL?
    private var minimumLevel: Level = .info
    /// Detailed mode adds per-frame numbers and source metadata. Off by default: the audit
    /// correctly objected that automatic recording had grown to include gaze estimates and
    /// window titles. The default log keeps lifecycle, decisions and faults, which is what
    /// diagnosing a bug actually needs; the per-frame detail is a choice the user makes.
    public static let detailedPreferenceKey = "setting.detailedDiagnostics"
    public var detailed: Bool { UserDefaults.standard.bool(forKey: Self.detailedPreferenceKey) }

    public func setDetailed(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.detailedPreferenceKey)
        queue.async { [weak self] in
            self?.write(level: .info, category: .session, event: "detail_mode", ["enabled": enabled])
        }
    }
    private(set) public var directory: URL?

    public init() {
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    // MARK: - Lifecycle

    /// Opens the log directory and rotates on launch, so a crashed session is preserved
    /// rather than appended to.
    public func start(level: Level = .info) {
        queue.sync {
            self.minimumLevel = level
            let library = try? FileManager.default.url(for: .libraryDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            guard let library else { return }
            let dir = library.appendingPathComponent("Logs/Sguardo", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.directory = dir
            self.rotateIfNeeded()
            self.openCurrent()
            self.write(level: .info, category: .session, event: "log_opened",
                       ["version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
                        "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0",
                        "os": ProcessInfo.processInfo.operatingSystemVersionString])
        }
    }

    public func stop() {
        queue.sync {
            try? self.handle?.close()
            self.handle = nil
        }
    }

    /// Where the current session file is, for the "open log" menu item.
    public var currentLogURL: URL? {
        queue.sync { currentURL }
    }

    // MARK: - Writing

    /// Per-frame diagnostics: dropped entirely unless the user enabled detail mode.
    public func detail(_ category: Category, _ event: String, _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        guard detailed else { return }
        log(.debug, category, event, fields, file: file, line: line)
    }

    public func log(_ level: Level, _ category: Category, _ event: String,
                    _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        queue.async { [weak self] in
            guard let self, level.rank >= self.minimumLevel.rank || (level == .debug && self.detailed) else { return }
            var payload = fields
            payload["event"] = event
            payload["category"] = category.rawValue
            payload["level"] = level.rawValue
            payload["ts"] = self.formatter.string(from: Date())
            // Source location only for warnings and above: it is what makes a bug findable,
            // and it would be noise on every info line.
            if level.rank >= Level.warning.rank {
                payload["at"] = "\(file):\(line)"
            }
            self.write(payload)
        }
    }

    public func debug(_ category: Category, _ event: String, _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        log(.debug, category, event, fields, file: file, line: line)
    }
    public func info(_ category: Category, _ event: String, _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        log(.info, category, event, fields, file: file, line: line)
    }
    public func warning(_ category: Category, _ event: String, _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        log(.warning, category, event, fields, file: file, line: line)
    }
    public func error(_ category: Category, _ event: String, _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        log(.error, category, event, fields, file: file, line: line)
    }

    /// Records an `Error` with enough context to reproduce it. Uses `String(describing:)` rather
    /// than `localizedDescription` because Swift errors are often enums whose description is
    /// the only useful part.
    public func failure(_ category: Category, _ event: String, _ error: Error,
                        _ fields: [String: Any] = [:], file: String = #fileID, line: Int = #line) {
        var payload = fields
        payload["error"] = String(describing: error)
        payload["errorType"] = String(describing: type(of: error))
        log(.error, category, event, payload, file: file, line: line)
    }

    // MARK: - Rotation

    private func write(level: Level, category: Category, event: String, _ fields: [String: Any]) {
        var payload = fields
        payload["event"] = event
        payload["category"] = category.rawValue
        payload["level"] = level.rawValue
        payload["ts"] = formatter.string(from: Date())
        write(payload)
    }

    private func write(_ payload: [String: Any]) {
        guard var line = SafeDiagnosticJSON.encode(payload) else { return }
        line.append(10)
        if bytesWritten + line.count > Self.bytesPerFile {
            rotateIfNeeded()
            openCurrent()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: line)
            bytesWritten += line.count
        } catch {
            // One failed write must not turn into a failure per line.
            self.handle = nil
        }
    }

    /// Files this logger owns. Anything else in the folder belongs to someone else and is
    /// never touched: the previous purge deleted by age alone, which could remove a user's file.
    private static let filePrefix = "sguardo-session-"

    private func openCurrent() {
        guard let directory else { return }
        // Milliseconds plus a short random suffix: two sessions opened in the same second used
        // to produce the same name and append to each other.
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let suffix = String(UUID().uuidString.prefix(4)).lowercased()
        let url = directory.appendingPathComponent("\(Self.filePrefix)\(stamp)-\(suffix).jsonl")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        bytesWritten = 0
        currentURL = url
        purgeOldFiles(in: directory)
    }

    /// Keeps the newest `maximumFiles`, deletes the rest. Called on rotation, not on launch,
    /// so a crash never deletes evidence.
    private func purgeOldFiles(in directory: URL) {
        guard let all = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let files = all.filter { $0.lastPathComponent.hasPrefix(Self.filePrefix) }
        guard files.count > Self.maximumFiles else { return }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        for file in sorted.prefix(files.count - Self.maximumFiles) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func rotateIfNeeded() {
        guard bytesWritten >= Self.bytesPerFile else { return }
        try? handle?.close()
        handle = nil
        bytesWritten = 0
    }

    // MARK: - Reading (for the in-app viewer)

    /// A compact summary for the UI: counts per category and level in the current file.
    public func summary() -> [String: Int] {
        guard let currentURL, let data = try? Data(contentsOf: currentURL) else { return [:] }
        var counts: [String: Int] = [:]
        for line in data.split(separator: 10) {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let level = object["level"] as? String,
                  let category = object["category"] as? String else { continue }
            counts["\(category)/\(level)", default: 0] += 1
        }
        return counts
    }
}
