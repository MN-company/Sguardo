import SwiftUI
import GazeCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
@main struct SguardoApp: App {
    static let boardWindowID = "SguardoBoard"
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model=Model()
    @State private var recordsDiagnostics = false
    @State private var keyMonitor: Any?
    @AppStorage(Camera.irisPreferenceKey) private var preferIris = false
    var body: some Scene {
        WindowGroup {
            Board(model:model).frame(minWidth:1000,minHeight:700)
                .onDisappear {
                    model.stopDesktop()
                    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                    keyMonitor = nil
                }
                .onAppear {
                    DiagnosticLog.shared.start()
                    // The main board is the first window that can become main; a Settings
                    // window must never be promoted to floating or zoomed by mistake.
                    if let board = NSApp.windows.first(where: { $0.canBecomeMain }) {
                        board.identifier = NSUserInterfaceItemIdentifier(SguardoApp.boardWindowID)
                        board.level = .floating
                        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                            board.setFrame(NSScreen.main?.visibleFrame ?? board.frame, display: true)
                        } else {
                            board.zoom(nil)
                        }
                        model.handleWindowGeometryChange(window: board)
                    }
                    model.start()
                    // Escape is the guaranteed way out of calibration for someone who
                    // cannot use a mouse. It is handled here, not in a menu, because a
                    // disabled menu item is unreachable with the gaze.
                    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        if event.keyCode == 53 {                      // Escape
                            Task { @MainActor in model.abortCurrentFlow() }
                            return nil
                        }
                        // Space pauses a calibration and resumes it. Holding fifty fixations in
                        // a row is the most eye-tiring part of the app and the only way out used
                        // to be Escape, which discarded the work: a break had to be impossible.
                        // Space is free here because during calibration nothing else wants it.
                        // `isARepeat` matters more than it looks. Holding Space sends a keyDown
                        // every ~100 ms, and each one used to toggle: the log shows pause and
                        // resume alternating ten times a second, which reads as "the app froze
                        // when I pressed Space". One press, one toggle.
                        if event.keyCode == 49, model.machine.activity.isAbortable, !event.isARepeat {
                            Task { @MainActor in model.toggleCalibrationPause() }
                            return nil
                        }
                        if event.keyCode == 49, model.machine.activity.isAbortable { return nil }
                        let isLessThan = event.characters == "<"
                            || event.charactersIgnoringModifiers == "<"
                            || (event.keyCode == 10 && !event.modifierFlags.contains(.shift))
                        if event.modifierFlags.contains(.control), isLessThan {
                            Task { @MainActor in model.togglePauseShortcut() }
                            return nil
                        }
                        return event
                    }
                }
        }.windowStyle(.hiddenTitleBar)
        Settings {
            SettingsView(model: model)
        }
        .commands { CommandGroup(replacing:.newItem) {}
            CommandMenu("Webcam") {
                Text(model.camera.usesExperimentalIris ? "Tracker attuale: MediaPipe" : "Tracker attuale: Vision")
                Text(String(format: "Filtro puntatore: %.2f Hz", model.filterCutoff))
                Text(String(format: "Snap magnetico: pull %.0f%% · isteresi attiva", model.snapPull * 100))
                Toggle("Snap magnetico", isOn: Binding(
                    get: { model.snapEnabled },
                    set: { model.setSnap(enabled: $0) }
                ))
                .disabled(model.demo)
                Toggle("Usa MediaPipe al prossimo avvio", isOn: $preferIris)
                    .disabled(model.demo || Camera.installedRuntime == nil)
                Divider()
                Button("Riprova webcam") { model.beginCalibration(); model.camera.retryManually() }.disabled(model.demo)
                Button("Cancella calibrazione del tracker attuale") {
                    if let profile = model.activeCalibrationProfile { CalibrationStore.clear(profile) }
                    model.beginCalibration()
                }.disabled(model.demo)
                Button("Pausa / Riprendi (Ctrl + <)") { model.togglePauseShortcut() }
                    .keyboardShortcut("<", modifiers: [.control])
                    .disabled(model.calibrating)
                Button(model.desktopActive ? "Ferma controllo Mac" : "Controlla il Mac con gli occhi") {
                    if model.desktopActive { model.stopDesktop() } else { model.startDesktop() }
                }.keyboardShortcut("g",modifiers:[.command,.shift]).disabled(model.demo)
                Button("Controlla permessi") { model.checkPermissions() }.disabled(model.demo)
                Button("Esporta diagnostica sintetica…") { DiagnosticExport.present() }.disabled(model.demo)
                Divider()
                SettingsLink { Text("Impostazioni… (mouse e tastiera)") }
                    .keyboardShortcut(",", modifiers: [.command])
                Toggle("Salva diagnostica in questa sessione", isOn: $recordsDiagnostics)
                    .disabled(model.demo)
                    .onChange(of: recordsDiagnostics) { _, enabled in
                        if enabled {
                            do {
                                try model.stats.start()
                                model.stats.log("recording_started", model.diagnosticConfiguration)
                                model.status = "Registrazione diagnostica locale attiva, fino a 2 MB."
                            } catch {
                                recordsDiagnostics = false
                                model.status = "Impossibile creare il log diagnostico locale."
                            }
                        } else {
                            model.stats.stop()
                        }
                    }
                Button("Apri il log diagnostico") {
                    if let url = DiagnosticLog.shared.currentLogURL { NSWorkspace.shared.open(url) }
                }
                Button("Rivela la cartella dei log") {
                    if let dir = DiagnosticLog.shared.directory { NSWorkspace.shared.open(dir) }
                }
                Toggle("Mostra misure del tracking", isOn: $model.showDiagnostics).disabled(model.demo)
            } }
        MenuBarExtra("Sguardo",systemImage:"eye") {
            if model.desktopActive {
                Button("Ferma controllo Mac") { model.stopDesktop() }
            } else {
                Button("Controlla il Mac") { model.startDesktop() }.disabled(!model.isReady)
            }
            Text(model.desktopActive ? "Controllo attivo · Esc per fermare" : model.status)
            SettingsLink { Text("Impostazioni…") }
            Button("Esci") { model.stopDesktop(); NSApp.terminate(nil) }
        }
    }
}
struct Board: View {
    @ObservedObject var model: Model
    private func statusPill(_ text: String, active: Bool) -> some View {
        let fill: Color = active ? Color.cyan.opacity(0.22) : Color.white.opacity(0.08)
        let foreground: Color = active ? .cyan : Color.secondary
        return Text(text)
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(fill))
            .foregroundStyle(foreground)
            .accessibilityLabel(text)
    }

    @ViewBuilder
    private var header: some View {
        HStack(spacing: 10) {
            Text("SGUARDO").font(.headline).tracking(4)
            Spacer()
            Button("Controlla il Mac") { model.startDesktop() }
                .buttonStyle(.borderedProminent).disabled(!model.isReady || model.demo)
            // The badges that used to live here — "SNAP 82%", "Tasto 3", "0.72 s" — changed on
            // every frame. They were a constant reason to look at the top right corner, which
            // is the corner the user asked to stop needing, and they told nothing actionable:
            // the snapped key is already visible as the highlighted tile, the dwell is visible
            // as its progress bar, and the snap strength is a setting. Kept behind diagnostics.
            if model.showDiagnostics {
                snappingBadges
            }
            Text(model.demo ? "DEMO" : (model.isPaused ? "IN PAUSA" : "SOLO LOCALE"))
                .foregroundStyle(.cyan)
        }
    }

    @ViewBuilder
    private var snappingBadges: some View {
        let snapLabel: String = model.snapEnabled
            ? "SNAP \(Int((model.snapPull * 100).rounded()))%"
            : "SNAP OFF"
        statusPill(snapLabel, active: model.snapEnabled)
        if let region = model.snappedRegion {
            statusPill("Tasto \(region + 1)", active: true)
        }
        if model.dwellDuration > 0 {
            statusPill(String(format: "%.2f s", model.dwellDuration), active: model.systemOneFast)
        }
    }

    /// White while calibrating, when the option is on. One place, read by the text colour too.
    private var boardBackground: Color {
        model.usesWhiteBoard ? Color(white: 0.97) : Color(red: 0.035, green: 0.06, blue: 0.09)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Calibration runs on white.
                //
                // The screen is the largest light source in the room, and during calibration it
                // is otherwise a dark surface reflecting nothing: the face is lit only by
                // ambient light, which is the noisiest condition for landmark detection. A
                // white screen puts roughly a stop of extra illumination on the face at 55 cm.
                //
                // The counter-effect is the pupil light reflex: a bright field constricts the
                // pupil, and a 2.5 mm pupil has less edge to localise than a 6 mm one. The
                // trade-off is unresolved without a live measurement, so the colour is a
                // setting and defaults to white because the illumination gain is certain while
                // the pupil loss depends on the person.
                boardBackground
                // One predicate decides what the board shows. It used to be `calibrating`,
                // which was false during the guided test and the motion check — so those flows
                // drew the keyboard and their target dot was never rendered. The app then said
                // "look at each point" with nothing to look at.
                if let failure = model.calibrationFailure {
                    VStack(spacing: 20) {
                        Text("Calibrazione non superata").font(.largeTitle.bold())
                        Text(failure).font(.title2)
                        Text(model.precision).font(.headline).multilineTextAlignment(.center)
                        if model.calibrationFailureRates.count == 5 {
                            let labels = ["Alto sinistra", "Alto destra", "Basso sinistra", "Basso destra", "Zona neutra"]
                            ForEach(0..<5, id: \.self) { i in
                                HStack {
                                    Text(labels[i]).frame(width: 150, alignment: .leading)
                                    ProgressView(value: model.calibrationFailureRates[i]).frame(width: 220)
                                    Text(String(format: "%.0f%%", 100 * model.calibrationFailureRates[i])).monospacedDigit()
                                }
                            }
                            Text("Soglia di copertura per zona: 60%.")
                        }
                        HStack(spacing: 24) {
                            Button("Ricalibra") { model.beginCalibration() }.keyboardShortcut(.defaultAction)
                            Button("Annulla") { model.dismissCalibrationFailure() }.keyboardShortcut(.cancelAction)
                        }
                        Text("Nessun riavvio automatico. Puoi leggere i risultati con calma.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.desktopActive {
                    VStack(spacing:18) {
                        Text("Controllo Mac attivo").font(.largeTitle.bold())
                        Text("Guarda direttamente le finestre del Mac. Fissa per fare clic; sposta lo sguardo prima del clic successivo.")
                            .multilineTextAlignment(.center)
                        ProgressView(value:model.desktopProgress).frame(width:240)
                        Button("Ferma controllo Mac") { model.stopDesktop() }.keyboardShortcut(.cancelAction)
                        Text("Esc o un clic fisico arrestano il controllo. Puoi usare il Dock o altre app.")
                    }.padding(36).frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if model.guidedActive {
                    ScienceTrialOverlay(model: model, size: geo.size)
                } else if model.machine.activity.drawsStimulus {
                    CalibrationOverlay(model: model, size: geo.size)
                } else {
                    keyboardLayer(in: geo.size)
                }
            }
            .foregroundStyle(model.usesWhiteBoard ? Color.black : Color.white)
            .clipped()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.setForeground(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.setForeground(false)
        }
        // Only the board defines the gaze mapping: resizing Settings must never invalidate a
        // calibration, so notifications are matched on the board identifier.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
            guard let window = note.object as? NSWindow,
                  window.identifier?.rawValue == SguardoApp.boardWindowID else { return }
            model.handleWindowGeometryChange(window: window)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { note in
            guard let window = note.object as? NSWindow,
                  window.identifier?.rawValue == SguardoApp.boardWindowID else { return }
            model.handleWindowGeometryChange(window: window)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            if model.desktopActive { model.stopDesktop(reason:"Configurazione display cambiata.") }
            if let board = NSApp.windows.first(where: { $0.identifier?.rawValue == SguardoApp.boardWindowID }) {
                model.handleWindowGeometryChange(window: board)
            }
        }
    }

    private func calibrationLayer(in size: CGSize) -> some View {
        // Delegated to `CalibrationOverlay`, which puts the state at the fixation point instead
        // of in the top-left corner the user has to look away from.
        CalibrationOverlay(model: model, size: size)
    }

    @ViewBuilder
    private func keyboardLayer(in size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            composition
            // The confirmation of the last choice, next to the draft it belongs to.
            HStack(spacing: 10) {
                SelectionEcho(text: model.lastSelectionEcho, token: model.selectionToken)
                hintLine
            }
            statusLine
            if model.showDiagnostics && model.foreground {
                Text(model.diagnosticsLabel).font(.caption).monospacedDigit()
            }
        }
        .padding(26)
        .frame(width: size.width, height: size.height * 0.32, alignment: .topLeading)

        ForEach(Array(model.tiles.enumerated()), id: \.element.id) { index, tile in
            tileView(index: index, tile: tile, in: size)
        }
        if let p = model.gaze {
            pointerView(at: p, in: size)
        }
    }

    private var composition: some View {
        // The draft is the thing the user is *making*. It was a 74-point scroll box at the very
        // top of a 32%-height header, above the tiles, which for a gaze user means looking away
        // from the keyboard to check the result — repeatedly, and every check costs a saccade
        // back down. It is now the largest text on the board, and the most recent line is
        // anchored so the eye finds the caret without searching.
        ScrollViewReader { reader in
            ScrollView {
                Text(model.text.isEmpty ? "La composizione appare qui." : model.text + "\u{200B}")
                    .font(.system(size: 34, weight: .medium, design: .default))
                    .tracking(0.5)
                    .foregroundStyle(model.text.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .id("composition")
            }
            .frame(height: 96)
            .onChange(of: model.text) { _, _ in
                withAnimation(.easeOut(duration: 0.12)) {
                    reader.scrollTo("composition", anchor: .bottom)
                }
            }
        }
    }

    private var hintLine: some View {
        Text(model.pending.isEmpty ? idleHint : "Gruppi: " + model.pending)
            .font(.title3)
            .foregroundStyle(lockedColor)
            .accessibilityLabel(model.pending.isEmpty
                                ? "Stato della selezione"
                                : "Gruppi in corso: \(model.pending)")
    }

    /// The hint must describe what actually unlocks. Measured against `Dwell.update`, where
    /// `locked` is cleared only by time spent in the neutral strip: an earlier version said
    /// "guarda un riquadro", which does nothing while locked and trapped anyone following it.
    /// This text and that code are kept in step by `Checks/Composition/main.swift`.
    private var idleHint: String {
        if model.demo { return "Zona neutra · usa mouse o tasti 1-4" }
        if model.screenReplyStage == .reading {
            return "Leggo lo schermo e preparo una risposta…"
        }
        if model.isPaused { return "In pausa · tieni lo sguardo su Riprendi per un secondo" }
        if model.isDwellLocked {
            // The old text sent the eyes to the top of the screen. It no longer has to: holding
            // a tile arms the keyboard. Say the cheaper thing first, the strip second.
            return "SBLOCCO · tieni lo sguardo su un tasto per circa un secondo"
        }
        return "PRONTO · fissa il punto al centro di un riquadro"
    }

    private var lockedColor: Color {
        (model.isDwellLocked && !model.demo && !model.isPaused) ? .orange : .cyan
    }

    private var statusLine: some View {
        Text(model.demo || model.foreground
             ? model.status
             : "Torna a Sguardo per riprendere la selezione.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    @ViewBuilder
    private func tileView(index: Int, tile: Tile, in size: CGSize) -> some View {
        let region = model.regions[index]
        // A tile is a real, focusable control in every mode, not only in the demo. Without
        // this the keyboard exists only for the gaze: someone using VoiceOver, a head
        // pointer or a switch has no way to activate a key. Space/Return activate, Tab moves
        // between tiles, and VoiceOver gets an explicit named action.
        Group {
            if tile.isEnabled {
                Button { model.select(index) } label: {
                    GazeTile(tile: tile, region: region,
                             progress: model.hover == tile.id ? model.progress : 0,
                             isSnapped: model.isSnapped(indexFor: tile.id),
                             isArmed: !model.isDwellLocked,
                             onWhite: model.calibrating && model.calibrationUsesWhiteBackground)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tile.title)
                .accessibilityHint(tile.subtitle)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(named: "Seleziona") { model.select(index) }
                .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [])
                .disabled(model.calibrating)
            } else {
                GazeTile(tile: tile, region: region, progress: 0, isSnapped: false,
                         isArmed: false,
                         onWhite: model.calibrating && model.calibrationUsesWhiteBackground)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tile.title)
                    .accessibilityHint(tile.subtitle)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .frame(width: size.width * region.w, height: size.height * region.h)
        .position(x: size.width * (region.x + region.w / 2),
                  y: size.height * (region.y + region.h / 2))
    }

    @ViewBuilder
    private func pointerView(at p: Point, in size: CGSize) -> some View {
        let snapped = model.snappedRegion != nil
        // The ring is the uncertainty halo: it grows with sigma, which is honest but tiring.
        // Measured against the fatigue complaint, a large bright circle that never stops moving
        // is the loudest object on the screen, and it is telling the user something they cannot
        // act on in the moment. It is now dim while travelling and replaced entirely by the
        // tile highlight while snapped — the state the two cues encode is the same, and the
        // quieter one is enough.
        let diameter = min(300, size.width * model.sigma * 2)
        Circle()
            .stroke(Color.cyan.opacity(snapped ? 0.0 : 0.30), lineWidth: snapped ? 2.5 : 1)
            .frame(width: diameter, height: diameter)
            .overlay(
                Circle()
                    .fill(snapped ? Color.cyan : Color.white)
                    .frame(width: snapped ? 9 : 7, height: snapped ? 9 : 7)
            )
            .position(x: min(max(4, size.width * p.x), size.width - 4),
                      y: min(max(4, size.height * p.y), size.height - 4))
            .allowsHitTesting(false)
    }
}
