import Foundation
import AppKit

/// The reply-from-screen flow: read what is on screen, propose a sentence, let the user accept,
/// edit or discard it with the same gaze gestures used everywhere else.
///
/// This exists because composing letter by letter costs 7-9 seconds per word. Most of what
/// someone with eye-only input needs to send is a *reply*, and a reply is a confirmation.
/// Thirty words of typing become one fixation.
///
/// The user is never forced down this path: the group keyboard is still one tile away, and an
/// accepted proposal lands in the normal composition field where every existing correction
/// control still works on it.
extension Model {

    /// Reads the frontmost window in the background and prepares up to three proposals.
    func beginScreenReply() {
        guard !shadow else { status = "Shadow: lettura dello schermo disabilitata."; return }
        guard !demo else {
            status = "La lettura dello schermo richiede la webcam e i permessi."
            return
        }
        guard let destination = insertion.target, !destination.isTerminated else {
            status = "Scegli prima l'app della conversazione in Sistema → Destinazione."
            return
        }
        let targetPID = destination.processIdentifier
        screenReplyStage = .reading
        screenProposals = []
        status = "Leggo lo schermo…"
        DiagnosticLog.shared.info(.text, "screen_reply_started", ["model": ScreenContext.modelAvailable])
        let started = Date()
        // A single cancellable task per request, with an identifier so a late completion can
        // be recognised and discarded. The audit found the previous version left tasks alive
        // after navigation: a slow answer reopened the page the user had already left.
        screenReplyTask?.cancel()
        let requestID = UUID()
        screenReplyRequest = requestID
        screenReplyTask = Task { [weak self] in
            guard let self else { return }
            let result = await ScreenContext.readScreenAndPropose(targetPID: targetPID)
            guard !Task.isCancelled else {
                DiagnosticLog.shared.info(.text, "screen_reply_cancelled", [:])
                return
            }
            await MainActor.run {
                // Late, stale or cancelled: anything that is not the current request is dropped.
                guard self.screenReplyRequest == requestID, !Task.isCancelled,
                      self.insertion.target?.processIdentifier == targetPID else { return }
                guard let result else {
                    self.screenReplyStage = .none
                    self.status = "Non riesco a leggere lo schermo. Apri la conversazione e riprova."
                    return
                }
                let (reading, proposal) = result
                var proposals: [String] = []
                if let proposal { proposals.append(proposal) }
                // Two more candidates from the same reading: asking the model again gives
                // variety without a second screenshot.
                if ScreenContext.modelAvailable, proposal != nil {
                    let secondRequest = requestID
                    Task { [weak self] in
                        let second = await ScreenContext.proposeReply(for: reading)
                        await MainActor.run {
                            guard let self, self.screenReplyRequest == secondRequest,
                                  self.screenReplyStage == .choosing else { return }
                            if let second, !self.screenProposals.contains(second) {
                                self.screenProposals.append(second)
                            }
                        }
                    }
                }
                self.screenProposals = proposals
                self.screenReading = reading
                DiagnosticLog.shared.info(.text, "screen_reply_ready", [
                    "proposals": proposals.count,
                    "seconds": (Date().timeIntervalSince(started) * 1000).rounded() / 1000
                ])
                if proposals.isEmpty {
                    self.screenReplyStage = .none
                    self.status = "Nessuna risposta sensata trovata sullo schermo. Scrivi con i gruppi."
                } else {
                    self.screenReplyStage = .choosing
                    self.page = "reply"
                    self.status = "Fissa la risposta che vuoi. Puoi ritoccarla dopo."
                }
            }
        }
    }

    /// Accepts a proposal into the composition field. From here on it is ordinary text: the
    /// user can correct, delete or append exactly as with anything typed.
    func acceptScreenReply(_ index: Int) {
        guard screenProposals.indices.contains(index) else { return }
        let proposal = screenProposals[index]
        snapshot()
        text = text.isEmpty ? proposal : text + " " + proposal
        screenReplyStage = .inserting
        screenProposals = []
        page = "destination"
        DiagnosticLog.shared.info(.text, "reply_accepted", ["chars": proposal.count])
        status = "Risposta pronta. Scegli la destinazione per inserirla, oppure Correggi per ritoccarla."
    }

    func discardScreenReply() {
        screenReplyTask?.cancel()
        screenReplyTask = nil
        screenReplyRequest = nil
        screenReplyStage = .none
        screenProposals = []
        screenReading = nil
        page = "root"
        status = "Risposta scartata."
    }
}

/// Contextual completion during writing: refresh the suggestion at word boundaries, cancel on
/// navigation, and never let a late answer overwrite the current draft.
extension Model {

    /// Reading of the conversation, kept only while the flow is active and never written to disk.
    private(set) var conversationContext: String? {
        get { contextReadingStorage }
        set { contextReadingStorage = newValue }
    }

    /// Called when the composition reaches a word boundary. Cheap when disabled.
    func refreshContextSuggestion(now: Date, force: Bool = false) {
        guard contextSuggestionEnabled, !demo, !shadow, !calibrating,
              let destination = insertion.target, !destination.isTerminated else { return }
        let targetPID = destination.processIdentifier
        if contextSourcePID != targetPID {
            completionTask?.cancel(); completionTask = nil; completionRequest = nil
            conversationContext = nil; contextSuggestion = nil; lastCompletionDraft = nil
            contextSourcePID = targetPID
        }
        let pending = self.pending
        guard ContextCompletion.shouldRequest(draft: text,
                                              pendingGroups: pending,
                                              isFixing: hover != nil,
                                              lastRequestAt: lastCompletionRequest,
                                              now: now) || force else { return }
        guard let conversation = conversationContext, !conversation.isEmpty else {
            // Read the screen once, on the first request, then reuse it until the user asks
            // for a refresh. Continuous capture is exactly what the specification forbids.
            readConversationForCompletion(now: now, targetPID: targetPID)
            return
        }
        guard lastCompletionDraft != text else { return }
        lastCompletionDraft = text
        lastCompletionRequest = now
        let requestID = UUID()
        completionRequest = requestID
        completionTask?.cancel()
        let draftSnapshot = text
        completionTask = Task { [weak self] in
            let suggestion = await ContextCompletion.request(draft: draftSnapshot, conversation: conversation)
            await MainActor.run {
                guard let self, self.completionRequest == requestID,
                      self.text == draftSnapshot, self.insertion.target?.processIdentifier == targetPID else { return }
                self.contextSuggestion = suggestion?.text
            }
        }
    }

    /// Reads the frontmost window once for completion. Explicit, bounded, cancellable.
    private func readConversationForCompletion(now: Date, targetPID: Int32) {
        guard completionTask == nil else { return }
        lastCompletionRequest = now
        let requestID = UUID()
        completionRequest = requestID
        completionTask = Task { [weak self] in
            let reading: ScreenContext.Reading?
            if let captured = await ScreenContext.captureFrontWindow(targetPID: targetPID) {
                let text = ScreenContext.read(captured.image)
                reading = ScreenContext.Reading(text: text, usedModel: ScreenContext.modelAvailable,
                                                source: captured.app, seconds: 0)
            } else {
                reading = nil
            }
            await MainActor.run {
                guard let self, self.completionRequest == requestID,
                      self.insertion.target?.processIdentifier == targetPID else { return }
                self.conversationContext = reading?.text
                self.completionTask = nil
                DiagnosticLog.shared.info(.text, "completion_context_ready",
                                          ["chars": reading?.text.count ?? 0])
            }
        }
    }

    /// Drops the context. Called when the user leaves writing, changes destination, or asks.
    func clearConversationContext() {
        completionTask?.cancel()
        completionTask = nil
        completionRequest = nil
        conversationContext = nil
        contextSuggestion = nil
        lastCompletionDraft = nil
    }
}
