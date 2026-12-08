# Probe di misura usati negli esperimenti

Script autonomi eseguiti l'8/12/2026 su questo Mac (Fotocamera HD FaceTime, macOS 27.3,
Swift 6.2.3, CommandLineTools). Nessuno fa parte dell'app; nessuno invia dati fuori dal Mac.

| file | esperimento | misura prodotta |
|---|---|---|
| `vision-revision-probe.swift` | EXP-001 | revisioni Vision accettate (landmarks default=3; rev 4 rifiutata); `inputFaceObservations: [VNFaceObservation]` esiste; `VNDetectFaceCaptureOutputRequest` non esportato in Swift su questo SDK |
| `camera-inventory-probe.swift` | EXP-002 | formati/fps del dispositivo; sotto preset `.hd1280x720` il formato attivo è 1920×1080 |
| `camera-fps-probe.swift` | EXP-002 | ordine corretto del pin: `activeFormat` dopo `startRunning` tiene 1280×720 a 30.0–30.3 fps; prima, viene rinegoziato a 1080p |
| `format-cost-probe.swift` | EXP-001 | costo Vision per formato **senza volto** (4.4/5.2/15.9 ms p50): registrato ma NON usato per decisioni (early-exit del detector) |
| `lambda-grid-experiment.swift` | EXP-001 | griglia λ attuale vs estesa su sintetico: delta 0.0000 → modifica non conservata |

Compilazione (esempio, camera-fps): i probe con GazeVision/GazeCore si compilano come
`scripts/check-composition.sh` (moduli emessi + link); quelli AVFoundation-only con
`swiftc file.swift -o probe`. Il sorgente contiene il main completo.
