# EXP-001 — Posa della testa: assenza vs zero, e richiesta a due stadi

Data: 2026-12-08 · SHA di partenza: `23e645a` · branch: `docs/esplorazione-algoritmo-ui`

## Ipotesi

Il documento baseline (§3) riferisce yaw/pitch/roll "esattamente 0 in ogni frame" su questa
webcam. Verifica fatta: è una proprietà della **richiesta**, non della fotocamera. L'header
Vision (`VNObservation.h:128,133`, SDK CommandLineTools di questa macchina) attribuisce
yaw/pitch/roll a `VNDetectFaceRectanglesRequest` e dice esplicitamente che `nil` significa
"l'angolo non è stato calcolato". Il codice eseguiva solo `VNDetectFaceLandmarksRequest()`
(revisione di default 3, verificata con probe) e riempiva le colonne 5–7 con `?? 0`: tre
placeholder indistinguibili da una testa livellata.

Conseguenze misurate nella sessione reale del 12:36 (`sguardo-session-1796729212399-a6fe.jsonl`):

- `fit_conditioning` ×5 con `lambda = 0.032`, cioè il **bordo massimo** della griglia GCV
  (il fit chiede più regolarizzazione di quanta la griglia ne offre);
- `inlier_fraction` 0.41–0.46 (la metà dei punti entra nel fit con peso Huber ridotto);
- `validation_result`: RMSE 0.1395 (sotto soglia 0.20), worst 0.193 (sotto 0.28),
  `worst_hit_rate` **0.37 vs 0.60** → layout `unavailable`. La calibrazione è bocciata
  dal hit-rate per zona, non dall'errore.

La posa a zero non è da sola la causa del bocciamento, ma è l'unica colonna del fit che si
sa essere un placeholder: con la colonna reale, il fit può smettere di attribuire al
riquadro/occhio ciò che appartiene alla testa.

## Modifica (una variabile: la disponibilità della posa)

- `Observation.poseAvailable` (default `false`): separa "non misurata" da "zero".
- `FeatureLayout.poseIsMeasured`: unica funzione che interpreta il flag.
- `VisionLandmarks.observation(..., poseFromRectangles:)`: se true, esegue
  `VNDetectFaceRectanglesRequest` e passa le sue osservazioni a
  `VNDetectFaceLandmarksRequest.inputFaceObservations` (contratto verificato con probe:
  revisione 3 accettata, `inputFaceObservations: [VNFaceObservation]`). Il flag si legge in
  `Camera.swift` con la chiave `sguardo.vision.poseFromRectangles` (UserDefaults, **default
  off** — nessun cambiamento di comportamento finché non misurato su persona).
- `Calibration.poseMeasured` (decodifica retrocompatibile: file senza campo = `false`):
  fissato al fit come `rowPoseMeasured.allSatisfy`, dove la riga è misurata solo se tutti i
  suoi ~30 campioni lo erano.
- Guard in `Model.receive`: frame con disponibilità di posa diversa dal modello →
  `rejectedPose` + `poseRefusedFrames` + evento `pose_unmeasured` con frame/model nel log.
  Nessuna soglia di ammissione della tastiera è cambiata.

## Test (prima il test, poi il fix)

- `Checks/main.swift` — 6 nuovi check su `poseAvailable`/`poseIsMeasured`: 301 → **307** pass.
- `Checks/Composition/main.swift` — nuovo blocco: con lo stesso identico vettore di feature,
  il frame con posa è rifiutato da un modello a placeholder e il frame a placeholder è
  rifiutato da un modello con posa; contatore 0→1→2; lock e pagina invariati; col flag
  ripristinato i frame tornano accettati. Composizione **PASS** (2 flussi).
- `swift build`, `./scripts/check.sh` (307+116), `./scripts/check-composition.sh`,
  `swift run -c release gaze-bench --all`: tutti verdi; gaze-bench **identico** alla baseline
  (27.6/51.9/52.1 s; severe bias 0/3 invariato — nessuna regressione sintetica).

## Risultati e limiti

- Il flag è **off di default**: il costo della seconda request e l'effetto sul fit non sono
  misurabili senza una persona davanti alla webcam → gate reale **BLOCCATO**.
- Probe di latenza su formati espliciti **senza volto** (1920×1080 vs 1280×720 vs 640×480):
  p50 4.4/5.2/15.9 ms — non usabili come latenza con volto (early-exit del detector domina);
  registrati solo come costo di formato. Non decisionescono nulla.
- Fatto di dispositivo misurato: sotto `sessionPreset = .hd1280x720` il FaceTime HD consegna
  **1920×1080** (probe `activeFormat`), contraddicendo il commento in `Camera.swift:203` e i
  log reali (`stream_started` 1920×1080 in tutte le 7 sessioni di oggi, `age_ms` 82–240).
  Correggere il formato esplicito è un ticket separato (EXP-002 proposto).

## Procedura per il prossimo esperimento con persona (breve)

1. `defaults write` della chiave… no: il flag si imposta dall'app (Settings) o con
   `defaults write local.sguardo.prototype sguardo.vision.poseFromRectangles -bool true`
   prima di avviare da `swift run`.
2. Sessione di calibrazione completa; verificare nel log `pose_rejected`/`pose_unmeasured`
   e che `fit_conditioning` non scelga più sistematicamente `lambda = 0.032`.
3. Confronto paired flag on/off sulla stessa seduta (due calibrazioni, stessa postura),
   metriche: `validation_result` (rmse, worst_hit_rate), `collection_quality`,
   `residual_field`, `inlier_fraction`.
4. Promozione del default solo se worst_hit_rate e rmse migliorano su ≥2 sessioni.

## Esperimento collegato: griglia lambda (risultato negativo, mantenuto in registrazione)

Nei log reali GCV sceglie 4/5 volte il bordo massimo della griglia. Sintetico (30 seed × 3
livelli di contaminazione, `fitRobust` di produzione, train 49 punti / test su posizioni
intermedie mai viste): griglia attuale vs estesa fino a 0.256 → **delta 0.0000** e GCV mai al
bordo nel banco sintetico: il fixture non riproduce la firma reale (Huber assorbe i
contaminati sintetici; la firma reale suggerisce errori strutturati, non outlier). La griglia
attuale resta; cambiare la griglia senza dati reali non è giustificato.
