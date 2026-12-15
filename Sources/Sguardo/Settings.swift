import SwiftUI
import AppKit
import AVFoundation
import GazeCore

/// User-facing settings keys. Everything is stored in UserDefaults so the same values are
/// visible from the mouse/keyboard window, the gaze menu and the next launch.
enum SguardoSettings {
    static let snapEnabled = "setting.snapEnabled"
    static let snapPull = "setting.snapPull"
    static let comfort = "setting.comfort"
    static let longerDwell = "setting.longerDwell"
    static let largeTargets = "setting.largeTargets"
    static let sentenceAssist = "setting.sentenceAssist"
    static let acceptMultipleFaces = "setting.acceptMultipleFaces"
    static let eyeRefinement = "setting.eyeRefinement"
    static let whiteCalibration = "setting.whiteCalibration"
    static let showTracking = "setting.showTracking"
    static let contextSuggestion = "setting.contextSuggestion"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            snapEnabled: true,
            snapPull: 0.82,
            comfort: true,
            longerDwell: false,
            largeTargets: false,
            sentenceAssist: true,
            acceptMultipleFaces: false,
            eyeRefinement: true,
            whiteCalibration: true,
            showTracking: false,
            contextSuggestion: false
        ])
    }
}

/// Mouse- and keyboard-accessible settings. Every control is a standard SwiftUI control, so
/// it works with Tab/Shift-Tab, Space, arrows and VoiceOver without a gaze.
struct SettingsView: View {
    @ObservedObject var model: Model

    @AppStorage(SguardoSettings.snapEnabled) private var snapEnabled = true
    @AppStorage(SguardoSettings.snapPull) private var snapPull = 0.82
    @AppStorage(SguardoSettings.comfort) private var comfort = true
    @AppStorage(SguardoSettings.longerDwell) private var longerDwell = false
    @AppStorage(SguardoSettings.largeTargets) private var largeTargets = false
    @AppStorage(SguardoSettings.sentenceAssist) private var sentenceAssist = true
    @AppStorage(SguardoSettings.acceptMultipleFaces) private var acceptMultipleFaces = false
    @AppStorage(SguardoSettings.eyeRefinement) private var eyeRefinement = true
    @AppStorage(SguardoSettings.whiteCalibration) private var whiteCalibration = true
    @AppStorage(SguardoSettings.showTracking) private var showTracking = false
    @AppStorage(Camera.irisPreferenceKey) private var preferIris = false

    @State private var cameraStatus = "Non verificata"
    @State private var accessibilityStatus = "Non verificata"
    @State private var staleCalibrations = 0
    @State private var archivedCount = 0

    var body: some View {
        Form {
            Section("Controllo macOS") {
                Text("Puntatore di sistema su tutte le app. Prima verifica la calibrazione con la finestra ingrandita sul display da usare.")
                Toggle("Clic sinistro con fissazione",isOn:$model.desktopClicks).disabled(model.desktopActive)
                Slider(value:$model.desktopDwell,in:0.65...2.5,step:0.05) { Text("Durata clic") }.disabled(model.desktopActive)
                Text(String(format:"Fissazione: %.2f s · Esc o mouse per arrestare",model.desktopDwell))
                Button(model.desktopActive ? "Ferma controllo Mac" : "Avvia controllo Mac") {
                    if model.desktopActive { model.stopDesktop() } else { model.startDesktop() }
                }
                Text(model.status).font(.caption)
            }
            Section("Modello degli occhi") {
                Picker("Riconoscimento", selection: $preferIris) {
                    Text("Vision (integrato, predefinito)").tag(false)
                    Text("MediaPipe (sperimentale, al prossimo avvio)").tag(true)
                }
                .pickerStyle(.radioGroup)
                .disabled(Camera.installedRuntime == nil)
                .onChange(of: preferIris) { _, _ in model.refreshSettings() }
                Text(model.camera.usesExperimentalIris
                     ? "MediaPipe attivo. Usa il runtime locale in runtime/mediapipe."
                     : "Vision attivo: nessun modello da scaricare, nessuna rete.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Riconosci il viso anche con più persone (al prossimo avvio)",
                       isOn: $acceptMultipleFaces)
                    .onChange(of: acceptMultipleFaces) { _, _ in model.refreshSettings() }
                Text("Attivo: Sguardo usa il viso più grande e vicino, utile se un assistente compare nell'inquadratura. Disattivo (predefinito): rifiuta la scena ambigua, per non seguire la persona sbagliata.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Secondo passaggio sugli occhi (al prossimo avvio)", isOn: $eyeRefinement)
                    .onChange(of: eyeRefinement) { _, _ in model.refreshSettings() }
                Text("Ritaglia la zona degli occhi e la rianalizza ingrandita: la pupilla occupa più pixel e lo sguardo è più stabile. Costa una seconda analisi Vision per frame (circa 4 ms).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Mappatura dello sguardo") {
                // The user asked, all day, for "mapping and drift". This is the section that
                // answers it with numbers instead of adjectives: what the linear model leaves
                // behind, whether the second stage was accepted, and how much it is doing.
                LabeledContent("Errore del modello lineare") {
                    Text(model.calibration.error > 0 && model.calibration.error < 0.5
                         ? String(format: "%.2f%% dello schermo", model.calibration.error * 100)
                         : "Non misurato")
                        .monospacedDigit()
                }
                LabeledContent("Correzione del secondo stadio") {
                    if let field = model.residualField {
                        Text(String(format: "attiva · restano %.2f%% (era %.2f%%)",
                                    field.holdoutAfter * 100, field.holdoutBefore * 100))
                            .monospacedDigit()
                    } else {
                        Text(model.residualFieldNote.isEmpty ? "non attiva" : model.residualFieldNote)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Un modello lineare sbaglia di più ai bordi dello schermo che al centro: la lente, la prospettiva e la posizione dell'occhio rispetto all'asse non sono lineari. Il secondo stadio misura quell'errore sulla griglia di calibrazione e lo corregge con una superficie cubica. Viene attivato solo se migliora i punti di verifica che non ha visto: su una calibrazione già pulita viene rifiutato, perché non c'è nulla da correggere.")
                    .font(.caption).foregroundStyle(.secondary)
                if !model.residualFieldNote.isEmpty, model.residualField != nil {
                    Text("Ultima decisione: \(model.residualFieldNote)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                LabeledContent("Fase in movimento") {
                    if let pursuit = model.pursuitResult {
                        Text(pursuit.summary).monospacedDigit()
                            .foregroundStyle(pursuit.isValid ? .primary : .secondary)
                    } else {
                        Text(model.pursuitNote.isEmpty ? "non ancora misurata" : model.pursuitNote)
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Correzione di ampiezza") {
                    Text(String(format: "×%.3f", model.pursuitGainFactor))
                        .monospacedDigit()
                }
                Text("Durante la calibrazione il punto salta fra i nodi della griglia e si ferma su ciascuno. Serve perché i punti fermi non possono vedere due errori: il ritardo della pipeline e un'ampiezza sbagliata. Il salto è una saccade — un movimento balistico che non ha ritardo proprio — quindi quello che si misura è il ritardo della webcam, non quello dell'occhio. Un cerchio da seguire, provato prima, sommava i due e attribuiva alla webcam un ritardo che era dell'occhio.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Deriva applicata") {
                    Text(model.driftTransform.isIdentity
                         ? "nessuna"
                         : model.driftTransform.summary)
                        .monospacedDigit()
                }
                Text("La verifica periodica non misura più solo uno spostamento: misura anche scala e rotazione. Appoggiarsi indietro o ruotare la testa cambia la mappa in modo proporzionale, e una semplice traslazione lasciava l'errore ai bordi.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Puntatore") {
                Toggle("Snap magnetico sui tasti", isOn: $snapEnabled)
                    .onChange(of: snapEnabled) { _, value in model.setSnap(enabled: value) }
                Slider(value: $snapPull, in: 0.3...1.0, step: 0.05) {
                    Text("Forza dello snap")
                } minimumValueLabel: {
                    Text("Tenue")
                } maximumValueLabel: {
                    Text("Forte")
                }
                .onChange(of: snapPull) { _, _ in model.refreshSettings() }
                Text("Lo snap tiene il puntatore dentro un tasto e lo rilascia solo quando lo sguardo esce davvero: niente tremolio tra due tasti vicini.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Affaticamento") {
                Toggle("Modalità meno stanchezza", isOn: $comfort)
                    .onChange(of: comfort) { _, _ in model.refreshSettings() }
                Toggle("Fissaggi più lunghi (+0,45 s)", isOn: $longerDwell)
                    .onChange(of: longerDwell) { _, _ in model.refreshSettings() }
                Toggle("Usa sempre i tasti grandi", isOn: $largeTargets)
                    .onChange(of: largeTargets) { _, _ in model.refreshSettings() }
                Text("Con la modalità meno stanchezza non serve tornare in alto dopo ogni scelta: basta spostare lo sguardo sul tasto successivo.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Laboratorio") {
                Toggle("Confronta decoder bayesiano (solo osservazione)", isOn: $model.compareDecoders)
                    .disabled(model.demo)
                Text("Non seleziona tasti e non cambia la calibrazione. Registra soltanto conteggi numerici locali. Il doppio tracker richiede l’avvio sperimentale --dual-tracker-shadow, un runtime locale e una nuova calibrazione verificata.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Aiuto alla scrittura") {
                Toggle("Suggerisci la prossima parola della frase", isOn: $sentenceAssist)
                    .onChange(of: sentenceAssist) { _, _ in model.refreshSettings() }
                Text("Modello locale e verificabile: ordina le parole del lessico con bigrammi e associazioni semantiche, senza rete e senza generazione di testo.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Autorizzazioni") {
                LabeledContent("Fotocamera") {
                    HStack {
                        Text(cameraStatus).foregroundStyle(cameraStatus.contains("OK") ? .green : .orange)
                        Button("Verifica") { refreshPermissions() }
                    }
                }
                LabeledContent("Accessibilità") {
                    HStack {
                        Text(accessibilityStatus).foregroundStyle(accessibilityStatus.contains("OK") ? .green : .orange)
                        Button("Verifica") { refreshPermissions() }
                    }
                }
                HStack {
                    Button("Apri pannello Fotocamera") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                    }
                    Button("Apri pannello Accessibilità") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                Text("Se il promemoria di sistema non appare: in Accessibilità premi +, scegli \(Bundle.main.bundleURL.lastPathComponent) da \(Bundle.main.bundleURL.deletingLastPathComponent().path) e riavvia Sguardo. Il percorso dell'app resta fisso proprio perché macOS ricordi il permesso.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Calibra su sfondo bianco", isOn: $whiteCalibration)
                    .onChange(of: whiteCalibration) { _, _ in model.refreshSettings() }
                Text("Il bianco illumina il volto come un pannello luce: più segnale per i landmark. In cambio la pupilla si restringe, quindi l'occhio ha meno dettaglio. Confronta le due prove guidate per decidere quale conviene a te.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Confronto Science A/B") { model.beginGuidedTest() }
                        .disabled(model.demo || model.calibrating)
                    Text("Confronta tre decoder sullo stesso sguardo e una tastiera fissa. Nessuna scrittura esterna; report JSON con selezioni, astensioni, falsi tocchi e copertura. Chiudi le impostazioni dopo l’avvio.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Ricalibra ora") { model.beginCalibration() }
                    Button("Cancella calibrazione del tracker") { model.clearSavedCalibration() }
                }
                .disabled(model.demo)
                if staleCalibrations > 0 {
                    HStack {
                        Button("Archivia le \(staleCalibrations) calibrazioni vecchie") {
                            archivedCount = CalibrationStore.clearAll(keepingCurrentVersion: true)
                            staleCalibrations = CalibrationStore.staleFileCount()
                            model.status = "Archiviate \(archivedCount) calibrazioni non compatibili (restano nella cartella come removed-*)."
                        }
                        Text("Scritte da versioni precedenti: non sono compatibili e restano invisibili.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("Copia il percorso dell'app") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Bundle.main.bundleURL.path, forType: .string)
                    model.status = "Percorso copiato: incollalo in Accessibilità con +."
                }
                Text("In Accessibilità il percorso da scegliere è \(Bundle.main.bundleURL.path). Il permesso resta valido finché l'app non viene spostata.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Salute del segnale") {
                let report = model.health.report()
                LabeledContent("Stato") {
                    HStack {
                        Circle().fill(report.level == .healthy ? .green
                                      : (report.level == .degraded ? .yellow : .red))
                            .frame(width: 9, height: 9)
                        Text(report.summary)
                    }
                }
                LabeledContent("Misure") {
                    Text(report.scores.sorted { $0.key.rawValue < $1.key.rawValue }
                        .map { "\($0.key.rawValue) \(Int($0.value * 100))%" }
                        .joined(separator: " · "))
                        .font(.caption).monospacedDigit()
                }
                if model.repairExhausted {
                    Text("Il segnale resta instabile dopo più tentativi di riparazione. Il problema è probabilmente luce, webcam o postura: l'app ha smesso di tentare.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("L'app ripara da sola, senza interrompere una parola. Ogni correzione si annulla se non migliora le misure.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Come sta andando la sessione") {
                let quality = model.sessionQuality
                LabeledContent("Stato") {
                    HStack {
                        Circle()
                            .fill(qualityColor(quality.recommendation))
                            .frame(width: 9, height: 9)
                        Text(qualityLabel(quality.recommendation))
                    }
                }
                LabeledContent("Misure") {
                    Text(quality.summary).monospacedDigit().font(.caption)
                }
                .help("Tremore, errori stimati dalle correzioni, secondi per scelta")
                LabeledContent("Fissaggio attuale") {
                    Text(String(format: "%.2f s", model.dwellDuration))
                        .monospacedDigit()
                }
                if quality.recommendation == .verifyDrift || quality.recommendation == .recalibrate {
                    Button("Verifica la calibrazione ora") { model.beginDriftCheck() }
                        .disabled(model.demo || model.calibrating)
                    Text("Il tremore è più alto del solito: una verifica a tre punti corregge la deriva (spostamento, scala e rotazione) senza rifare tutto. Se non basta, l'app propone la calibrazione completa.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Non cambia cosa significa un fissaggio: solo quanto deve durare. Il tempo si allunga quando serve, e torna corto appena il tremore cala.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Contesto sullo schermo") {
                Toggle("Suggerisci la continuazione della frase", isOn: Binding(
                    get: { model.contextSuggestionEnabled },
                    set: { value in
                        model.contextSuggestionEnabled = value && !model.demo && !model.shadow
                        if !model.demo && !model.shadow { UserDefaults.standard.set(value, forKey: SguardoSettings.contextSuggestion) }
                        if model.contextSuggestionEnabled {
                            model.status = "Leggo la finestra davanti solo quando scrivi. macOS chiederà il permesso Registrazione schermo."
                        } else {
                            model.clearConversationContext()
                        }
                    }
                ))
                Text("Off per default. Quando è attivo, aprendo Parole l'app legge una volta la finestra davanti e propone una continuazione della tua bozza. Nessuno screenshot è salvato: il testo resta in memoria e sparisce quando esci dalla scrittura.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.contextSuggestionEnabled {
                    Button("Dimentica il testo letto") { model.clearConversationContext() }
                }
            }

            Section("Cosa ho imparato") {
                let personal = model.personal
                LabeledContent("Tremore tipico") {
                    Text(personal.tremor.samples > 0
                         ? String(format: "%.1f%% a riposo · %d misure", personal.tremor.calm * 100, personal.tremor.samples)
                         : "Non ancora misurato")
                        .monospacedDigit()
                }
                LabeledContent("Fissaggio preferito") {
                    Text(String(format: "%.2f s", personal.dwell.preferred)).monospacedDigit()
                }
                LabeledContent("Parole nuove") {
                    Text("\(personal.learnedWords.count)").monospacedDigit()
                }
                if !personal.learnedWords.isEmpty {
                    Text(personal.learnedWords.prefix(12).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Restano su questo Mac. Nessuna immagine, nessun landmark, nessun testo composto: solo numeri aggregati e parole singole.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Mostra il file") {
                        if let url = PersonalStore.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("Dimentica tutto", role: .destructive) {
                        model.forgetPersonal()
                        staleCalibrations = CalibrationStore.staleFileCount()
                    }
                }
                Text("Dimenticare tutto riporta l'app al comportamento di un'installazione nuova: verificalo con il tempo per parola nella sezione successiva.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Diagnostica") {
                Toggle("Registra dettaglio per fotogramma", isOn: Binding(
                    get: { DiagnosticLog.shared.detailed },
                    set: { DiagnosticLog.shared.setDetailed($0) }
                ))
                Text("Off per default. La scelta resta memorizzata. Quando è attivo il log include misure per ogni fotogramma e le coordinate stimate: più utile per un bug, più dati sul disco. Il log normale registra avvii, decisioni, guasti e riparazioni.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Apri il log di questa sessione") {
                    if let url = DiagnosticLog.shared.currentLogURL { NSWorkspace.shared.open(url) }
                }
                Toggle("Mostra misure del tracking", isOn: $showTracking)
                    .onChange(of: showTracking) { _, value in model.showDiagnostics = value }
                LabeledContent("Tremore misurato") {
                    Text(String(format: "%.1f%% dello schermo", model.tremor * 100))
                        .monospacedDigit()
                }
                LabeledContent("Fissaggio richiesto") {
                    Text(String(format: "%.2f s", model.dwellDuration))
                        .monospacedDigit()
                }
                LabeledContent("Tasto agganciato") {
                    Text(model.snappedRegion.map { "Tasto \($0 + 1)" } ?? "Nessuno")
                        .monospacedDigit()
                }
                LabeledContent("Percorso dell'app") {
                    Text(Bundle.main.bundleURL.path).font(.caption).textSelection(.enabled)
                }
                LabeledContent("Stato") {
                    Text(model.status).font(.caption).lineLimit(2)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, minHeight: 620)

        .onAppear {
            refreshPermissions()
            staleCalibrations = CalibrationStore.staleFileCount()
            model.showDiagnostics = showTracking
        }
    }

    private func qualityColor(_ recommendation: SessionQuality.Recommendation) -> Color {
        switch recommendation {
        case .normal: return .green
        case .rest: return .yellow
        case .verifyDrift: return .orange
        case .recalibrate: return .red
        }
    }

    private func qualityLabel(_ recommendation: SessionQuality.Recommendation) -> String {
        switch recommendation {
        case .normal: return "Regolare"
        case .rest: return "Affaticamento iniziale: fissaggi più lunghi"
        case .verifyDrift: return "Conviene verificare la calibrazione"
        case .recalibrate: return "Ricalibrazione consigliata a fine parola"
        }
    }

    private func refreshPermissions() {
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        cameraStatus = switch camera {
        case .authorized: "OK"
        case .notDetermined: "Da richiedere al primo avvio"
        case .denied: "Negata"
        default: "Limitata"
        }
        accessibilityStatus = model.hasAccessibility ? "OK" : "Da concedere"
    }
}
