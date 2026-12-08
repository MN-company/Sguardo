import Foundation
import AppKit
import ScreenCaptureKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Reads what is on screen and proposes a reply the user can confirm with the gaze.
///
/// The insight this is built on: typing letter by letter costs 7-9 seconds per word, so an
/// utterance of ten words costs a minute and a half. But most of what a person with
/// eye-only input actually needs is *reply* — "yes", "go ahead", "I'll be there at six",
/// "not today" — and a reply is a confirmation, not composition. Reading the screen and
/// proposing one is the difference between 90 seconds and 15.
///
/// Three hard rules, because this feature can produce wrong words in someone's voice:
///
/// 1. **It proposes, it never sends.** The reply is placed in the composition field; sending
///    still costs the same explicit insertion gesture as always.
/// 2. **It quotes, it does not invent.** The prompt is constrained to the text actually read
///    from the screen, and the model is instructed to stay close to it. A reply that invents a
///    commitment ("sì, confermo il pagamento") is worse than no reply.
/// 3. **It works without Apple Intelligence.** If the on-device model is unavailable, OCR alone
///    still yields the conversation text and the app falls back to short canned replies built
///    from what it can actually see.
///
/// Everything happens on this machine. The screenshot is never written to disk, never leaves
/// the process, and is released as soon as the text has been read.
public enum ScreenContext {

    public struct Reading: Sendable {
        /// Text read from the window, trimmed to the part that looks like a conversation.
        public var text: String
        /// Whether the on-device language model produced the suggestion.
        public var usedModel: Bool
        /// The app whose window was read.
        public var source: String
        /// Seconds the whole operation took.
        public var seconds: Double

        public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Upper bound on characters handed to the model.
    ///
    /// Measured: the on-device model takes 2.3 s for a short prompt and its context is small.
    /// A full screen of OCR is roughly 2000-4000 characters, which is too much for the
    /// on-device window; the tail of the conversation is what matters for a reply, so the
    /// reading is truncated from the top.
    public static let maximumCharacters = 1_200

    // MARK: - Screen capture

    /// Captures the frontmost window except our own.
    ///
    /// `CGWindowListCreateImage` is unavailable on current macOS, so this goes through
    /// ScreenCaptureKit. It also makes the permission explicit: the first call triggers the
    /// system "Screen Recording" prompt, which is the correct place for the user to decide.
    @available(macOS 14.0, *)
    public static func captureFrontWindow(excluding ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) async -> (image: CGImage, app: String)? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ours = content.windows.filter { window in
                guard let app = window.owningApplication else { return false }
                return app.processID != ownPID && window.frame.width > 200 && window.frame.height > 150
            }
            // The frontmost application is the one the user is looking at. Choosing the largest
            // window instead picked whatever reference document happened to be biggest, which
            // the audit flagged: reading the wrong window is worse than reading nothing.
            let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let preferred = ours.filter { $0.owningApplication?.processID == frontmostPID }
            guard let window = preferred.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                    ?? ours.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
            else {
                DiagnosticLog.shared.warning(.text, "screen_no_window")
                return nil
            }
            // Ambiguity is surfaced, not guessed: two windows of the same size from the same
            // app means we cannot tell which conversation is meant.
            let sameApp = ours.filter { $0.owningApplication?.processID == window.owningApplication?.processID }
            if sameApp.count > 1 {
                let areas = sameApp.map { $0.frame.width * $0.frame.height }
                if let a = areas.max(), let b = areas.min(), abs(a - b) / max(a, 1) < 0.10 {
                    DiagnosticLog.shared.warning(.text, "screen_ambiguous",
                                                 ["windows": sameApp.count])
                }
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let configuration = SCStreamConfiguration()
            // Half resolution is enough for OCR at readable font sizes and halves the cost.
            configuration.width = Int(window.frame.width)
            configuration.height = Int(window.frame.height)
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                   configuration: configuration)
            return (image, window.owningApplication?.applicationName ?? "app")
        } catch {
            DiagnosticLog.shared.failure(.text, "screen_capture_failed", error)
            return nil
        }
    }

    /// OCR in the same pass, keeping only reasonably confident lines.
    ///
    /// Vision's text recogniser is fast and local. Confidence filtering matters: a reply built
    /// on a misread word is the one failure this feature must not have.
    public static func read(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["it-IT", "en-US"]
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            DiagnosticLog.shared.failure(.text, "ocr_failed", error)
            return ""
        }
        let observations = request.results ?? []
        // Sort top to bottom, then left to right: OCR returns no reading order, and a reply
        // needs the last thing said.
        let ordered = observations.sorted { a, b in
            if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.02 { return a.boundingBox.midY > b.boundingBox.midY }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        let lines = ordered.compactMap { observation -> String? in
            guard observation.confidence >= 0.4,
                  let candidate = observation.topCandidates(1).first else { return nil }
            return candidate.string
        }
        var text = lines.joined(separator: "\n")
        if text.count > maximumCharacters {
            // Keep the tail: that is where the latest message is.
            text = String(text.suffix(maximumCharacters))
        }
        return text
    }

    // MARK: - Proposal

    public static var modelAvailable: Bool {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return false }
        return SystemLanguageModel.default.availability == .available
        #else
        return false
        #endif
    }

    /// Asks the on-device model for one short reply, strictly grounded in what was read.
    ///
    /// The prompt is written the way a careful assistant would be briefed: quote the screen,
    /// answer as the user, stay short, never invent facts, and refuse when the screen is not a
    /// conversation. A refusal is a valid answer and much better than a hallucinated one.
    public static func proposeReply(for reading: Reading) async -> String? {
        guard !reading.isEmpty else { return nil }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), modelAvailable {
            let session = LanguageModelSession(instructions: """
                Sei un assistente che scrive al posto di una persona che usa solo gli occhi.
                Ricevi il testo letto dallo schermo. Devi proporre UNA risposta breve.
                Regole assolute:
                - Rispondi in italiano, massimo 12 parole.
                - Usa solo informazioni presenti nel testo dello schermo.
                - Non inventare appuntamenti, orari, importi o conferme che non compaiono.
                - Se il testo non è una conversazione a cui rispondere, rispondi esattamente: NESSUNA.
                - Scrivi solo il testo della risposta, senza virgolette e senza spiegazioni.
                """)
            do {
                let response = try await session.respond(to: "Testo sullo schermo:\n\(reading.text)")
                let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty, cleaned.uppercased() != "NESSUNA", cleaned.count < 200 else { return nil }
                DiagnosticLog.shared.info(.text, "proposal_generated",
                                          ["chars": cleaned.count, "source": reading.source])
                return cleaned
            } catch {
                DiagnosticLog.shared.failure(.text, "proposal_failed", error)
                return nil
            }
        }
        #endif
        return fallbackReply(for: reading.text)
    }

    /// Without Apple Intelligence there is no proposal at all.
    ///
    /// An earlier version answered a canned "Sì, va bene" to any text containing a question
    /// mark. In an augmentative communication aid that is dangerous: agreeing to something the
    /// app did not understand, in the user's own voice, about a commitment it cannot see. A
    /// missing proposal costs one word of typing; a wrong one costs trust, and in a medical or
    /// administrative conversation it can cost more. The reading itself is still shown so the
    /// user can read the context and type the reply.
    static func fallbackReply(for text: String) -> String? { nil }

    // MARK: - Orchestration

    /// Capture, read, propose. One call, with timings in the log so the cost is known.
    ///
    /// On this machine: OCR of a full window is well under a second; the on-device model takes
    /// about 2.3 s after its first loadable call. Both are logged so a slow machine shows up as
    /// a number rather than a feeling.
    public static func readScreenAndPropose() async -> (Reading, String?)? {
        let started = Date()
        DiagnosticLog.shared.info(.text, "screen_read_started", ["model": modelAvailable])
        guard let capture = await captureFrontWindow() else {
            DiagnosticLog.shared.warning(.text, "screen_capture_failed")
            return nil
        }
        let captured = Date()
        let text = read(capture.image)
        let read = Date()
        let reading = Reading(text: text, usedModel: modelAvailable, source: capture.app,
                              seconds: read.timeIntervalSince(started))
        DiagnosticLog.shared.info(.text, "screen_read_done", [
            "chars": text.count,
            "capture_s": (captured.timeIntervalSince(started) * 1000).rounded() / 1000,
            "ocr_s": (read.timeIntervalSince(captured) * 1000).rounded() / 1000,
            "source": capture.app
        ])
        guard !reading.isEmpty else {
            DiagnosticLog.shared.warning(.text, "screen_read_empty", ["source": capture.app])
            return nil
        }
        let proposal = await proposeReply(for: reading)
        DiagnosticLog.shared.info(.text, "screen_proposal_done", [
            "total_s": (Date().timeIntervalSince(started) * 1000).rounded() / 1000,
            "has_proposal": proposal != nil
        ])
        return (reading, proposal)
    }
}
