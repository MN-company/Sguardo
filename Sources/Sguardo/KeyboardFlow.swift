import AppKit
import GazeCore

extension Model {
    private var groupEntryPage: String {
        preferences.permitsCompactLayout(quality: layout) ? "dense" : "pairs"
    }

    var literalChunks: [[String]] {
        let characters = literalStack.last ?? []
        let chunkSize = max(1, (characters.count + 2) / 3)
        return (0..<3).map { Array(characters.dropFirst($0 * chunkSize).prefix(chunkSize)) }
    }

    var regions: [Region] {
        if page == "dense" && !isPaused {
            return CalibrationQuality.compactRegions
        }
        return CalibrationQuality.spaciousRegions
    }

    var tiles: [Tile] {
        func tile(_ i: Int, _ a: String, _ b: String = "", enabled: Bool = true) -> Tile {
            Tile(id: String(i), title: a, subtitle: b, isEnabled: enabled)
        }
        if isPaused {
            return [tile(0, "Riprendi", "Fissa, poi torna alla zona neutra"), tile(1, "—", enabled: false), tile(2, "—", enabled: false), tile(3, "—", enabled: false)]
        }
        switch page {
        case "root":
            // Four doors. The first is the new one and the reason this screen exists: most
            // messages a person with eye-only input sends are *replies*, and a reply can be
            // read off the screen instead of typed. Writing is still right there, second.
            return [
                tile(0, "Rispondi", contextSuggestionHint),
                tile(1, "Scrivi", "Gruppi di lettere"),
                tile(2, "Correggi", "Annulla · spazio · cancella"),
                tile(3, "Sistema", "Pausa · calibra · inserisci")
            ]
        case "dense":
            let showWords = sentenceAssistEnabled && !evidence.isEmpty
            return (0..<8).map { tile($0, Lexicon.groups[$0].uppercased()) }
                + [showWords ? tile(8, "Parole") : tile(8, "Altro / indietro")]
        case "pairs":
            return (0..<4).map { tile($0, Lexicon.groups[$0 * 2].uppercased() + " / " + Lexicon.groups[$0 * 2 + 1].uppercased()) }
        case "groups":
            let wordHint = suggestedWords.first ?? "Completamenti e lettere esatte"
            return [
                tile(0, Lexicon.groups[selectedPair * 2].uppercased()),
                tile(1, Lexicon.groups[selectedPair * 2 + 1].uppercased()),
                sentenceAssistEnabled && !evidence.isEmpty
                    ? tile(2, "Parole", wordHint)
                    : tile(2, "Lettera esatta", "Alfabeto, cifre e punteggiatura"),
                tile(3, "Menu")
            ]
        case "words":
            // Context completion comes first when it exists: it is the shortest path to the
            // next phrase, and the T9 suggestions remain right below it. A suggestion the user
            // does not want costs one "Indietro".
            var list: [Tile] = []
            if let completion = contextSuggestion, contextSuggestionEnabled {
                list.append(tile(0, completion, "Continua la frase · fissa per accettare"))
            } else {
                let words = suggestedWords
                list.append(words.isEmpty
                            ? tile(0, "Nessuna parola compatibile", enabled: false)
                            : tile(0, words[0]))
            }
            let words = suggestedWords
            if contextSuggestion != nil, words.count >= 1, contextSuggestionEnabled {
                list.append(tile(1, words[0]))
            } else if words.count >= 2 {
                list.append(tile(1, words[1]))
            } else {
                list.append(tile(1, "—", enabled: false))
            }
            return list + [tile(2, "Lettera esatta", "Scrivi una parola fuori dizionario"), tile(3, "Indietro")]
        case "edit":
            // Two recovery tiles that are honest about what they do: "Annulla" goes back one
            // step, "Continua" returns to exactly where the undo came from. The hints come from
            // the stack, so the label cannot disagree with the action.
            let recovery = RecoveryPresentation.tiles(for: recoveryStack)
            return [
                tile(0, recovery.undoTitle, recovery.undoHint, enabled: recovery.undoEnabled),
                tile(1, recovery.continueTitle, recovery.continueHint, enabled: recovery.continueEnabled),
                tile(2, "Cancella", "Un gruppo o un carattere"),
                tile(3, "Indietro")
            ]
        case "system":
            // The retry replaces the *destination* slot, never Pausa: a user whose camera
            // died still needs every other escape (pause, calibrate, back) in its usual
            // place, and muscle memory should not be rewritten by a hardware fault.
            return [
                tile(0, "Pausa"),
                driftAnchorDue
                    ? tile(1, "Verifica deriva", "Cinquanta secondi di precisione: due punti")
                    : tile(1, "Calibrazione", "Controlla deriva o ricalibra"),
                showRetryTile
                    ? tile(2, "Riprova webcam", "La webcam non risponde: riprova ora")
                    : tile(2, "Destinazione", "\(insertion.target?.localizedName ?? "Non scelta") · inserimento"),
                tile(3, "Indietro")
            ]
        case "calibration":
            return [
                tile(0, "Verifica rapida", "Due punti per correggere la deriva"),
                tile(1, "Verifica movimento", "Misura il ritardo seguendo un punto"),
                tile(2, "Regolazioni", "Tempo di fissazione e tasti grandi"),
                tile(3, "Ricalibra", "Ripeti calibrazione e verifica")
            ]
        case "reply":
            let proposals = screenProposals
            return (0..<3).map { index in
                index < proposals.count
                    ? tile(index, proposals[index])
                    : tile(index, "—", enabled: false)
            } + [tile(3, "Scarta", "Torna alla tastiera")]
        case "guided":
            if let report = guidedReport {
                return [
                    tile(0, report.pursuitResult.followed
                         ? String(format: "Errore %.1f%%", report.staticResult.meanError * 100)
                         : "Segnale instabile", report.verdict, enabled: false),
                    tile(1, String(format: "Ritardo %.0f ms", report.pursuitResult.lagMilliseconds),
                         "Misurato inseguendo il punto", enabled: false),
                    tile(2, "Salva riepilogo", "CSV numerico, nessun testo"),
                    tile(3, "Fine")
                ]
            }
            return [
                tile(0, guidedActive ? "In corso" : "Pronto", calibrationMessage, enabled: false),
                tile(1, "—", enabled: false),
                tile(2, "—", enabled: false),
                tile(3, "Annulla", "Interrompi la prova")
            ]
        case "motion":
            let result = motionResult
            return [
                tile(0, "Ripeti", "Segui di nuovo il punto"),
                tile(1, result?.isValid == true ? "Ritardo " + String(format: "%.0f ms", (result?.latency ?? 0) * 1000) : "—",
                     result?.summary ?? "", enabled: false),
                tile(2, "Indietro"),
                tile(3, "—", enabled: false)
            ]
        case "preferences":
            return [
                tile(0, "Meno stanchezza", preferences.comfort ? "Attivo · fissaggi corti" : "Fissa per attivare i fissaggi corti"),
                tile(1, "Fissaggi più lunghi", preferences.longerDwell ? "Attivo" : "Fissa per aggiungere 0,45 secondi"),
                tile(2, preferences.preferLargeTargets ? "Tasti piccoli" : "Tasti grandi",
                     preferences.preferLargeTargets ? "Fissa per tornare al layout compatto" : "Fissa per usare sempre quattro regioni"),
                tile(3, "Indietro")
            ]
        case "destination":
            return [
                tile(0, "Inserisci", "\(text.count) caratteri → \(insertion.target?.localizedName ?? "nessuna app")"),
                tile(1, "Scegli app"),
                tile(2, "Indietro"),
                tile(3, "Torna a scrivere")
            ]
        case "confirm":
            return [
                tile(0, "Conferma inserimento", "\(text.count) caratteri → \(insertion.target?.localizedName ?? "demo")"),
                tile(1, "Annulla"),
                tile(2, "Annulla"),
                tile(3, "Annulla")
            ]
        case "apps":
            let slice = Array(appChoices.dropFirst(appOffset).prefix(2))
            return (0..<2).map { tile($0, $0 < slice.count ? slice[$0].localizedName ?? "App" : "—", enabled: $0 < slice.count) }
                + [tile(2, "Altre app"), tile(3, "Indietro")]
        case "literalMenu":
            return [tile(0, "Minuscole"), tile(1, "Maiuscole"), tile(2, "Cifre e simboli"), tile(3, "Fine")]
        case "literal":
            return literalChunks.enumerated().map { index, chunk in
                let label = chunk.map { character in
                    switch character {
                    case " ": return "Spazio"
                    case "\n": return "A capo"
                    default: return character
                    }
                }.joined(separator: " ")
                return tile(index, label.isEmpty ? "—" : label, enabled: !chunk.isEmpty)
            } + [tile(3, "Indietro")]
        default:
            return []
        }
    }

    /// Records the composition before an action that changes it. Feeds both the legacy text
    /// history and the recovery stack, which also remembers the page so "Continua" can return
    /// the user to exactly where the undo came from.
    func snapshot(label: String = "questa scelta") {
        history.append((text, evidence))
        if history.count > 100 { history.removeFirst() }
        recoveryStack.record(RecoveryStack.State(text: text, evidence: evidence,
                                                 page: page, label: label))
    }

    func select(_ i: Int) {
        let currentTiles = tiles
        guard currentTiles.indices.contains(i), currentTiles[i].isEnabled else { return }
        if isPaused { if i == 0 { isPaused = false; page = "root" }; return }
        switch page {
        case "root":
            switch i {
            case 0: beginScreenReply()
            case 1: page = groupEntryPage
            case 2: page = "edit"
            default: page = "system"
            }
        case "dense":
            if i < 8 {
                snapshot(label: Lexicon.groups[i].uppercased())
                // The evidence is the probability map the gaze produced, not a hard choice.
                let weights = lastEvidence.count == 9
                    ? Array(lastEvidence.prefix(8))
                    : (0..<8).map { $0 == i ? 1.0 : 0.001 }
                let sum = max(1e-8, weights.reduce(0, +))
                evidence.append(weights.map { max(0.001, $0 / sum) })
            } else if evidence.isEmpty || !sentenceAssistEnabled {
                page = "root"
            } else {
                page = "words"
            }
        case "pairs":
            selectedPair = i
            page = "groups"
        case "groups":
            if i < 2 {
                snapshot(label: Lexicon.groups[selectedPair * 2 + i].uppercased())
                let a = lastEvidence.count == 4 ? lastEvidence[0] : (i == 0 ? 1.0 : 0.01)
                let b = lastEvidence.count == 4 ? lastEvidence[1] : (i == 1 ? 1.0 : 0.01)
                var probs = Array(repeating: 0.002, count: 8)
                let norm = max(1e-8, a + b)
                probs[selectedPair * 2] = max(0.01, a / norm)
                probs[selectedPair * 2 + 1] = max(0.01, b / norm)
                probs[selectedPair * 2 + i] = max(probs[selectedPair * 2 + i], 0.51)
                evidence.append(probs)
                page = "pairs"
            } else if i == 2 {
                if evidence.isEmpty || !sentenceAssistEnabled {
                    literalStack.removeAll()
                    page = "literalMenu"
                } else {
                    page = "words"
                }
            } else {
                page = "root"
            }
        case "words":
            if i == 0, let completion = contextSuggestion, contextSuggestionEnabled {
                snapshot(label: "la continuazione contestuale")
                text = text + completion
                contextSuggestion = nil
                DiagnosticLog.shared.info(.text, "completion_accepted", ["chars": completion.count])
                page = "root"
                return
            }
            let words = suggestedWords
            if i < min(words.count, Lexicon.visibleSuggestionCount) {
                snapshot(label: words[i])
                text += words[i] + " "
                evidence = []
                page = "root"
            } else if i == 2 {
                literalStack.removeAll()
                page = "literalMenu"
            } else {
                page = "root"
            }
        case "literalMenu":
            if i == 3 {
                page = "root"
            } else {
                literalStack = [literalAlphabets[i].map { String($0) }]
                page = "literal"
            }
        case "literal":
            if i == 3 {
                if literalStack.count > 1 { literalStack.removeLast() }
                else { page = "literalMenu" }
                return
            }
            let chunk = literalChunks[i]
            guard let first = chunk.first else { return }
            if chunk.count == 1 {
                snapshot(label: first)
                text += first
                evidence.removeAll()
                if let alphabet = literalStack.first { literalStack = [alphabet] }
            } else {
                literalStack.append(chunk)
            }
        case "edit":
            if i == 0 {
                let current = RecoveryStack.State(text: text, evidence: evidence,
                                                  page: page, label: "questo punto")
                if let previous = recoveryStack.undo(current: current) {
                    text = previous.text
                    evidence = previous.evidence
                    noteCorrection()
                    status = "Annullato. Continua per tornare dove eri."
                    DiagnosticLog.shared.info(.decision, "recovered_undo",
                                              ["depth": recoveryStack.depth])
                }
                return
            }
            if i == 1 {
                if let resumed = recoveryStack.resume() {
                    text = resumed.text
                    evidence = resumed.evidence
                    page = resumed.page
                    status = "Ripreso dal punto in cui eri."
                    DiagnosticLog.shared.info(.decision, "recovered_resume", ["page": resumed.page])
                }
                return
            }
            if i == 2 {
                snapshot(label: "Cancella")
                if !evidence.isEmpty { evidence.removeLast() }
                else if !text.isEmpty { text.removeLast() }
            }
            page = "root"
        case "system":
            if i == 0 { isPaused = true; clearSelectionAnchor() }
            if i == 1 {
                if driftAnchorDue { beginScheduledDriftCheck() } else { page = "calibration" }
            }
            if i == 2 {
                if showRetryTile {
                    showRetryTile = false
                    status = "Riprovo la webcam…"
                    camera.retryManually()
                } else {
                    page = "destination"
                }
            }
            if i == 3 { page = "root" }
        case "calibration":
            if i == 0 { beginDriftCheck() }
            if i == 1 { beginMotionCheck() }
            if i == 2 { page = "preferences" }
            if i == 3 { beginCalibration() }
        case "preferences":
            if i == 0 {
                preferences.comfort.toggle()
                UserDefaults.standard.set(preferences.comfort, forKey: SguardoSettings.comfort)
            }
            if i == 1 {
                preferences.longerDwell.toggle()
                UserDefaults.standard.set(preferences.longerDwell, forKey: SguardoSettings.longerDwell)
            }
            if i == 2 {
                preferences.preferLargeTargets.toggle()
                UserDefaults.standard.set(preferences.preferLargeTargets, forKey: SguardoSettings.largeTargets)
            }
            if i == 3 { page = "calibration" }
        case "reply":
            if i == 3 { discardScreenReply() } else { acceptScreenReply(i) }
        case "guided":
            if i == 2 { exportGuidedReport() }
            if i == 3 { cancelGuidedTest() }
        case "motion":
            if i == 0 { beginMotionCheck() }
            if i == 2 { cancelMotionCheck() }
        case "destination":
            if i == 0 {
                if demo || (shadow && !text.isEmpty) || (!text.isEmpty && insertion.target?.isTerminated == false) { page = "confirm" }
                else { status = text.isEmpty ? "Scrivi qualcosa prima di inserire." : "Scegli un'app aperta come destinazione." }
            }
            if i == 1 {
                appChoices = NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                    .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
                appOffset = 0
                page = "apps"
            }
            if i == 2 { page = "system" }
            if i == 3 { page = "root" }
        case "apps":
            if i < 2, appOffset + i < appChoices.count { insertion.target = appChoices[appOffset + i]; page = "destination" }
            if i == 2 { appOffset = appOffset + 2 < appChoices.count ? appOffset + 2 : 0 }
            if i == 3 { page = "destination" }
        case "confirm":
            if i == 0 {
                if demo || shadow {
                    status = shadow ? "Shadow: inserimento simulato, nessun testo inviato." : "In demo il testo rimane in Sguardo."
                    if shadow { DiagnosticLog.shared.info(.decision, "shadow_insert", ["characters": text.count]) }
                }
                else { insertion.insert(text) { [weak self] message in self?.status = message } }
            }
            page = "root"
        default:
            page = "root"
        }
    }

    var pending: String {
        evidence.map { p in
            guard let best = p.indices.max(by: { p[$0] < p[$1] }), best < Lexicon.groups.count else { return "" }
            return Lexicon.groups[best]
        }.joined(separator: " · ")
    }
}
