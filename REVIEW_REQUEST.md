# REVIEW_REQUEST — per la revisione tecnica indipendente

Contesto per chi revisiona: il mandato (pacchetto `Sguardo-Implementation`) chiede precisione,
latenza, durata calibrazione e usabilità. Le misure [S]/[R] sono definite in `METRICS.md`.
Tutto è locale; nessun dato di volto esce dal Mac.

## Decisioni architetturali da rivalutare

1. **Normal equation + inversione di Gauss-Jordan nel fit** (`GazeCore/Core.swift`,
   `weightedNormal`/`solveWeighted`/`inverse`). È O(n³) con n=12 e riempie con cicli annidati;
   funziona, ma per i ticket futuri (più colonne, Huber IRLS completo, campo residuo) una
   decomposizione QR o l'approccio augmented-least-squares del riferimento
   `examples/calibration.py` sarebbe più stabile. Valutare se riscrivere **prima** di aggiungere
   colonne (es. posa reale), non dopo.
2. **GCV su training set (non out-of-fold)** in `generalizedCrossValidation` + griglia λ che
   termina a 0.032. I log reali mostrano 4/5 fit al bordo massimo (EXP-001): se il reviewer
   concorda che è un segnale di sottoregolarizzazione strutturale, la priorità è misurare su
   persona con la posa reale PRIMA di toccare la griglia (il banco sintetico non riproduce la
   firma: dettagli in EXP-001).
3. **Filtro feature-prima-mappatura** (mediana5+one-euro sul punto mappato, poi magnete):
   il protocollo del pacchetto chiede di misurare raw/mapped/filtered separatamente. Il banco
   misura filtrato vs raw, non la catena completa con timestamp irregolari. Vale un replay
   con timestamp perturbati prima di fidarsi della catena.
4. **Dwell su frame-timestamp con tolleranza stale 250 ms** (`Model.receive` + `Dwell.update`
   300 ms): un frame vecchio 200 ms avanza comunque il dwell col proprio tempo. Il guard di
   generazione (`FrameKey` del pacchetto, examples/TrackerContracts.swift) non è implementato:
   valutare se i 250 ms sono il giusto compromesso o se serve un gate esplicito di generazione.
5. **Magnete a 0.82 applicato prima dell'evidenza di selezione** (l'evidenza è calcolata
   pre-magnete, ma il candidato finale è il tasto agganciato): doc/HANDOFF segnala bug di
   auto-referenza corretti; meriterebbe un test di ablation magnete ON/OFF su dwell reale.
6. **`Checks/main.swift` vs `Tests/GazeCoreTests/CoreTests.swift`**: doppia fonte di verità con
   runner diversi (uno eseguibile con CommandLineTools, l'altro no). Consolidare.

## Problemi non risolti

1. **Nessuna calibrazione mai passata su persona.** Ultimo tentativo (8/12): worst_hit_rate
   0.37 vs 0.60. Le cause candidate (posa placeholder, sotto-regolarizzazione al bordo, soglie
   "provvisorie" mai validate) sono documentate ma non gerarchizzate con dati reali.
2. **`severe_bias_spacious` 0/3 con 1 attivazione errata** nel bench e2e [S] — aperto da più
   iterazioni, mai risolto.
3. **`swift test` non eseguibile** nell'ambiente (solo CommandLineTools, niente XCTest module).
4. **Pursuit non raggiunto** nell'ultima sessione reale: 5 refit + retry outlier arrivano alla
   verifica senza mai misurare latenza/guadagno — la catena di retry consuma il budget fit
   (limite 5) prima della fase. Non ho una riproduzione deterministica.
5. **Latenza con volto** 720p vs 1080p: non misurabile senza persona; i probe senza volto
   non sono rappresentativi (early-exit del detector, documentato in EXP-001/002).

## Ipotesi ancora da verificare

- H1: con la posa reale (`sguardo.vision.poseFromRectangles` ON) il GCV esce dal bordo λ e
  worst_hit_rate sale sopra 0.60. (EXP-001, procedura scritta, gate BLOCCATO su persona.)
- H2: il pin 720p (`049fd05`) riduce `median_delay_ms`/`p95_delay_ms` in `tracking_summary`
  (atteso da misure precedenti: 10–16 ms vs 22–65 ms). Verificare alla prima sessione.
- H3: la firma GCV-al-bordo è causata da errori strutturati (distorsione), non da outlier
  (Huber li smorza nel banco sintetico). Se H3 è vera, serve la superficie residua o la posa,
  non più ridge.
- H4: il passaggio eye-refinement ON aggiunge disponibilità/qualità a parità di latenza
  (HANDOFF-DEEPSEEK lo considera ipotesi non misura). Ablation prevista dal protocollo.
- H5: le soglie di verifica (RMSE 0.20/0.065, hit-rate 0.60) sono calibrate su un profilo
  sintetico e non su webcam reale — verificare con i dati della prima calibrazione riuscita.

## Alternative tecnologiche (valutate, con motivo dello stato)

- **MediaPipe Face Landmarker** (Apache-2.0, 478 punti, iride esplicita): adapter esiste e
  funziona; replay EOTT RMSE 0.2326 "segnale insufficiente"; runtime 102 MB non distribuito.
  È il candidato principale se il confronto a parità di frame (protocollo §3) non passa con
  Vision. Serve manifest con SHA256 e licenza del `.task` prima di distribuirlo.
- **SaccadeJS (appearance, 128 embedding)**: licenza MIT codice; pacchetto richiede verifica
  tarball+pesi; ticket P4 del mandato non ancora iniziato.
- **FAZE/L2CS/ETH-XGaze**: licenze pesi non chiare o research-only → esclusi dalla
  distribuzione (docs/05-fonti.md). Non ripetere la valutazione senza cambio di licenza.
- Non riaprire: Kalman, OpenCV PnP, fusione binoculare, predizione traiettoria, profondità
  monoculare, >13 punti di calibrazione — tutti chiusi con misure in `docs/ESPLORAZIONE` e
  `docs/LIMITI-DI-PRECISIONE`.

## Punti del codice che richiedono attenzione durante l'audit

| punto | perché |
|---|---|
| `Sources/GazeVision/VisionLandmarks.swift` (intero flusso) | abbinamento per indice face↔carrier, fallback flag OFF, guardie nil |
| `Sources/Sguardo/Model.swift` pose guard + `poseRefusedFrames` | comportamento legacy (flag OFF) deve restare identico; verificare che non rifiuti profili v9 |
| `Sources/Sguardo/CalibrationFlow.swift` `fittedRows`/`rowPoseMeasured` | il flag segue le righe effettivamente fittate (dopo lo scarto degli instabili) |
| `Sources/GazeCore/Core.swift` `Calibration.init(from:)` | decodifica retrocompatibile; attenzione a un futuro cambio di schema |
| `Sources/Sguardo/Camera.swift` `pinPreferredFormat` | ordine delle chiamate AVFoundation (dopo `startRunning`), fallback silenzioso |
| `Sources/Sguardo/Camera.swift` `captureOutput` | PTS→systemUptime ribasato (`age`), gate 250 ms, `no_sync_clock` |
| `Sources/GazeCore/Core.swift` `Dwell.update` | interazione lock/arming/uncertain/blockKey; gap>0.3 reset |
| `Sources/GazeCore/Core.swift` `generalizedCrossValidation`/`inverse` | stabilità numerica (vedi punto 1 sopra) |
| `Checks/Composition/main.swift` blocco "Pose availability (T02)" | asserzioni sul contatore dedicato; verificare che non sia vacuo |

## Come verificare autonomamente

```sh
swift build && ./scripts/check.sh && ./scripts/check-composition.sh
swift run -c release gaze-bench --all
# log attesi: 307 checks passed; 116 activity checks; 2 PASS composizione; bench identico a METRICS.md
```
