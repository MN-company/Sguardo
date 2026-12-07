import AppKit
import ApplicationServices

@MainActor final class TextInsertion {
    var target: NSRunningApplication?
    private var inProgress = false

    func insert(_ text: String, completion: @escaping (String) -> Void) {
        guard !text.isEmpty else { completion("Composizione vuota."); return }
        guard !inProgress else { completion("Inserimento già in corso."); return }
        guard let target, !target.isTerminated,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            completion("Scegli un’app di destinazione in Sistema.")
            return
        }
        DiagnosticLog.shared.info(.text, "insertion_requested",
                                  ["chars": text.count, "target": target.localizedName ?? "?"])
        guard AXIsProcessTrusted() else {
            DiagnosticLog.shared.error(.text, "insertion_no_accessibility")
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            completion("Accessibilità non concessa: in Impostazioni premi +, scegli \(Bundle.main.bundleURL.path), poi riprova.")
            return
        }
        let pid = target.processIdentifier
        inProgress = true
        _ = target.activate()
        Task { @MainActor in
            defer { inProgress = false }
            // Give macOS time to focus the target. Write only once, after focus is confirmed.
            for _ in 0..<8 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                try? await Task.sleep(for: .milliseconds(100))
                if target.isTerminated { break }
            }
            guard !target.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                DiagnosticLog.shared.error(.text, "insertion_target_inactive",
                                           ["terminated": target.isTerminated])
                completion("Destinazione non attiva. Inserimento annullato.")
                return
            }
            let message = write(text, to: pid, named: target.localizedName ?? "app selezionata")
            if message.contains("accettato") {
                DiagnosticLog.shared.info(.text, "insertion_ok", ["chars": text.count])
            } else {
                DiagnosticLog.shared.error(.text, "insertion_refused", ["reason": message])
            }
            completion(message)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func write(_ text: String, to pid: pid_t, named name: String) -> String {
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.35)
        guard let field = focusedField(of: app) else { return "Metti il cursore in un campo di testo." }
        var fieldPID: pid_t = 0
        guard AXUIElementGetPid(field, &fieldPID) == .success, fieldPID == pid else {
            return "Il campo appartiene a un’altra app. Inserimento annullato."
        }
        var subrole: CFTypeRef?
        let subroleResult = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
        guard subroleResult == .success || subroleResult == .attributeUnsupported || subroleResult == .noValue else {
            return "Impossibile verificare il tipo di campo. Inserimento annullato."
        }
        if (subrole as? String) == kAXSecureTextFieldSubrole {
            return "Campo protetto. Inserimento bloccato."
        }
        var writable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
              writable.boolValue else {
            return "Il campo non espone l’inserimento tramite Accessibilità."
        }
        guard let range = caretRange(in: field), range.length == 0 else {
            return "Posiziona il cursore senza selezionare testo, poi riprova."
        }
        guard let current = focusedField(of: app), CFEqual(current, field),
              let currentRange = caretRange(in: field),
              currentRange.location == range.location, currentRange.length == 0,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return "Il campo o il cursore è cambiato. Inserimento annullato."
        }
        let result = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        switch result {
        case .success:
            return "Inserimento accettato da \(name). Verifica il testo nella destinazione."
        case .cannotComplete:
            return "Esito incerto in \(name). Controlla il testo prima di riprovare."
        default:
            return "Inserimento rifiutato da \(name) (\(result.rawValue))."
        }
    }

    private func focusedField(of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private func caretRange(in field: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let rangeValue = unsafeBitCast(value, to: AXValue.self)
        var range = CFRange(location: -1, length: -1)
        guard AXValueGetValue(rangeValue, .cfRange, &range), range.location >= 0 else { return nil }
        return range
    }
}
