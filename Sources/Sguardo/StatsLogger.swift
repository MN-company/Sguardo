import Foundation

/// Optional local diagnostic log. Never captures images, landmarks or composed text.
@MainActor final class StatsLogger {
    private static let byteLimit = 2 * 1_024 * 1_024
    private var handle: FileHandle?
    private var bytesWritten = 0
    private let iso = ISO8601DateFormatter()
    private(set) var logURL: URL?

    func start() throws {
        if handle != nil { return }
        let library = try FileManager.default.url(for: .libraryDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        let directory = library.appendingPathComponent("Logs/Sguardo", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("session-\(UUID().uuidString).jsonl")
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        bytesWritten = 0
        logURL = url
    }

    func stop() {
        try? handle?.close()
        handle = nil
    }

    deinit { try? handle?.close() }

    func log(_ event: String, _ fields: [String: Any]) {
        guard let handle, bytesWritten < Self.byteLimit else { return }
        var payload = fields
        payload["event"] = event
        payload["ts"] = iso.string(from: Date())
        guard var line = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }
        line.append(10)
        guard line.count <= Self.byteLimit - bytesWritten else {
            bytesWritten = Self.byteLimit
            return
        }
        do {
            try handle.write(contentsOf: line)
            bytesWritten += line.count
        } catch {
            // Avoid retrying a failed write on each frame in this recording.
            bytesWritten = Self.byteLimit
        }
    }
}
// prova
