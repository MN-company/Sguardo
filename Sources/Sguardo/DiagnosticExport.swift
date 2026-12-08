import AppKit
import Foundation
import GazeCore
import UniformTypeIdentifiers

/// User-initiated export of allowlisted aggregate events only, no automatic upload.
@MainActor enum DiagnosticExport {
    static func present() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Sguardo-Diagnostics-Summary.json"
        panel.message = "Esporta solo eventi e misure consentite. Niente video, testo, percorsi o timestamp esatti."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task { @MainActor in
            do {
                try await Task.detached(priority: .utility) {
                    let manager = FileManager.default
                    let folder = manager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Sguardo")
                    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
                    let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                        .filter { $0.lastPathComponent.hasPrefix("sguardo-session-") && $0.pathExtension == "jsonl" }
                        .sorted { $0.lastPathComponent > $1.lastPathComponent }
                    let logs = files.prefix(12).reversed().compactMap { url -> Data? in
                        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                              values.isSymbolicLink != true, let size = values.fileSize, size <= 1_100_000 else { return nil }
                        return try? Data(contentsOf: url)
                    }
                    let summary = try DiagnosticSummary.encode(logs: logs)
                    try summary.write(to: destination, options: .atomic)
                    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                let alert = NSAlert()
                alert.messageText = "Esportazione diagnostica non riuscita"
                alert.informativeText = "Controlla la cartella di destinazione e la presenza dei log locali."
                alert.runModal()
            }
        }
    }
}
