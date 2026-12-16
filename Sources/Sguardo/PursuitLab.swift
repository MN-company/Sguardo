import SwiftUI
import GazeCore

/// Standalone research window. Never feeds Model, clipboard or keyboard.
private final class Probe: ObservableObject {
    let camera = Camera()
    @Published var status = "Webcam spenta"
    @Published var start: Double?
    @Published var ready = false
    var face = [PursuitCode.Sample]()
    var samples = [PursuitCode.Sample]()
    var now: Double { ProcessInfo.processInfo.systemUptime }

    func connect() {
        camera.onStatus = { [weak self] message in
            DispatchQueue.main.async { self?.status = message }
        }
        camera.onSample = { [weak self] observation, _, _ in
            DispatchQueue.main.async {
                guard let self, let o = observation, o.quality >= 0.55,
                      (0..<0.25).contains(self.now-o.time),
                      o.features.count == FeatureLayout.count,
                      o.features.allSatisfy(\.isFinite) else { return }
                if !self.ready { self.ready = true; self.status = "Pronta" }
                guard let start = self.start else { return }
                let t = o.time-start
                if t >= 0 && t < PursuitCode.duration {
                    self.face.append((t,o.features[8]))
                    self.samples.append((t,(o.features[1]+o.features[3])/2))
                }
            }
        }
        camera.start()
    }

    func run() {
        face.removeAll()
        samples.removeAll()
        let epoch = now+1
        start = epoch
        status = "Segui un pallino oppure fissa il centro"
        DispatchQueue.main.asyncAfter(deadline: .now()+1+PursuitCode.duration+0.25) { [weak self] in
            guard let self, self.start == epoch else { return }
            self.start = nil
            let row = PursuitCode.proposal(eyes: self.samples, face: self.face)
            self.status = (row.map { "Riga proposta \($0+1)" } ?? "Astensione") + " · \(self.samples.count) campioni"
            self.face.removeAll()
            self.samples.removeAll()
        }
    }
}

struct PursuitLab: View {
    @StateObject private var probe = Probe()
    var body: some View {
        VStack {
            Text("Prova locale • nessuna scrittura o registrazione video")
            Text(probe.status)
            TimelineView(.animation(paused: probe.start == nil)) { _ in
                GeometryReader { area in
                    let t = min(PursuitCode.duration,max(0,probe.now-(probe.start ?? probe.now)))
                    Text("+").position(x: area.size.width/2,y: area.size.height/2)
                    ForEach(0..<4) { row in
                        Text(String(row+1)).font(.title).foregroundStyle(.white)
                            .frame(width: 50,height: 50).background(.blue,in: Circle())
                            .position(x: area.size.width*(0.5+0.09*PursuitCode.offset(row: row,time: t)),
                                      y: area.size.height*(Double(row)+0.5)/4)
                    }
                }
            }
            HStack {
                if !probe.ready { Button("Consento e attivo la webcam") { probe.connect() } }
                else if probe.start == nil { Button("Avvia prova di 6 secondi") { probe.run() } }
                Button("Chiudi e spegni webcam") { NSApp.terminate(nil) }
            }
        }.padding().frame(minWidth: 720,minHeight: 540)
    }
}
