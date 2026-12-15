import AppKit
import ApplicationServices
import GazeCore

/// Session-local desktop mode. No window activation, no screen capture, no remote access.
/// Tagged synthesized events are ignored by the physical-input emergency stop monitor.
@MainActor final class DesktopControl {
    static let eventTag: Int64 = 0x5347554152444F
    private var engine = DesktopPointer()
    private var geometry: DesktopGeometry?
    private weak var board: NSWindow?
    private var displayID: CGDirectDisplayID?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var source: CGEventSource?
    private var originalLevel: NSWindow.Level = .normal
    private var lastValid: Double?
    private var lastPosted: Point?
    private var onStop: ((String)->Void)?
    var active: Bool { geometry != nil }
    var clicksEnabled = true
    var dwellSeconds = 0.9
    var clickRadius = 32.0

    private static func geometry(for window: NSWindow) -> (DesktopGeometry,CGDirectDisplayID)? {
        guard let screen = window.screen, let view = window.contentView,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        let cg = CGDisplayBounds(id), ns = screen.frame
        guard ns.width > 0, ns.height > 0 else { return nil }
        let rect = window.convertToScreen(view.convert(view.bounds,to:nil))
        let sx = cg.width/ns.width, sy = cg.height/ns.height
        guard let geometry = DesktopGeometry(boardX:Double(cg.minX+(rect.minX-ns.minX)*sx),
                    boardY:Double(cg.minY+(ns.maxY-rect.maxY)*sy),
                    boardWidth:Double(rect.width*sx),boardHeight:Double(rect.height*sy),
                    screenX:Double(cg.minX),screenY:Double(cg.minY),
                    screenWidth:Double(cg.width),screenHeight:Double(cg.height)) else { return nil }
        return (geometry,id)
    }

    private static func isStop(_ event: NSEvent) -> Bool {
        if event.type == .keyDown { return event.keyCode == 53 }
        return event.cgEvent?.getIntegerValueField(.eventSourceUserData) != eventTag
    }

    func start(window: NSWindow, clicks: Bool, dwell: Double, stop: @escaping (String)->Void) -> String? {
        guard !active, AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
            return "Concedi Accessibilità a Sguardo nelle impostazioni di macOS."
        }
        guard let (g,id) = Self.geometry(for:window) else {
            return "Ingrandisci la finestra sul display da controllare e verifica la calibrazione."
        }
        guard let source = CGEventSource(stateID:.privateState) else { return "Sorgente eventi macOS non disponibile." }
        let events: NSEvent.EventTypeMask = [.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching:events) { [weak self] event in
            if Self.isStop(event) { Task { @MainActor in self?.onStop?("Arresto manuale.") } }
        }
        guard let global else { return "Monitor di arresto globale non disponibile: controllo non avviato." }
        let local = NSEvent.addLocalMonitorForEvents(matching:events) { [weak self] event in
            guard Self.isStop(event) else { return event }
            Task { @MainActor in self?.onStop?("Arresto manuale.") }
            return event
        }
        guard let local else { NSEvent.removeMonitor(global); return "Monitor di arresto locale non disponibile." }
        self.globalMonitor = global; self.localMonitor = local
        self.geometry = g; displayID = id; board = window; self.source = source; onStop = stop
        self.clicksEnabled = clicks; dwellSeconds = min(3,max(0.65,dwell))
        clickRadius = min(44,max(22,g.screenWidth*0.022))
        originalLevel = window.level; window.level = .normal
        engine = DesktopPointer(); lastValid = nil; lastPosted = nil
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,NSWorkspace.sessionDidResignActiveNotification] {
            workspaceTokens.append(center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                Task { @MainActor in self?.onStop?("Sessione macOS sospesa.") }
            })
        }
        return nil
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil; localMonitor = nil
        for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceTokens.removeAll()
        if NSApp.isActive { board?.level = originalLevel }
        geometry = nil; displayID = nil; source = nil; board = nil; onStop = nil
        engine.missing(); lastValid = nil; lastPosted = nil
    }

    func missing() { engine.missing(); lastValid = nil; lastPosted = nil }
    func check(now:Double) {
        guard active else { return }
        guard AXIsProcessTrusted(),CGPreflightPostEventAccess() else { onStop?("Permesso di controllo revocato."); return }
        guard let board, let (current,id) = Self.geometry(for:board),
              id == displayID, current == geometry else { onStop?("Geometria del display cambiata. Verifica prima di riattivare."); return }
        if let lastValid, now-lastValid > 0.25 { missing() }
    }

    func observe(_ p:Point,time:Double,now:Double) -> Double {
        guard let geometry,let source,let position = geometry.position(p) else { missing(); return 0 }
        guard time.isFinite,(0...0.20).contains(now-time) else { missing(); return 0 }
        guard let step = engine.update(point:position,time:time,dwell:dwellSeconds,radius:clickRadius,clicks:clicksEnabled) else { return 0 }
        lastValid = time
        let location = CGPoint(x:step.position.x,y:step.position.y)
        if lastPosted.map({ $0.distance(step.position) >= 1 }) ?? true {
            guard let move = CGEvent(mouseEventSource:source,mouseType:.mouseMoved,mouseCursorPosition:location,mouseButton:.left) else {
                onStop?("Evento puntatore non disponibile."); return 0
            }
            move.setIntegerValueField(.eventSourceUserData,value:Self.eventTag)
            move.post(tap:.cghidEventTap); lastPosted = step.position
        }
        if step.click {
            guard AXIsProcessTrusted(),CGPreflightPostEventAccess(),
                  let down = CGEvent(mouseEventSource:source,mouseType:.leftMouseDown,mouseCursorPosition:location,mouseButton:.left),
                  let up = CGEvent(mouseEventSource:source,mouseType:.leftMouseUp,mouseCursorPosition:location,mouseButton:.left) else {
                onStop?("Clic non disponibile."); return 0
            }
            for event in [down,up] {
                event.setIntegerValueField(.eventSourceUserData,value:Self.eventTag)
                event.setIntegerValueField(.mouseEventClickState,value:1)
            }
            down.post(tap:.cghidEventTap); up.post(tap:.cghidEventTap)
            DiagnosticLog.shared.info(.decision,"desktop_click",["count":1])
        }
        return step.progress
    }
}
