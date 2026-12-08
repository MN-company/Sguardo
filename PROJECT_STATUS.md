# PROJECT_STATUS — Sguardo

Data: 2026-12-08 · HEAD: `049fd05` · baseline richiesta dall'audit: `23e645a` · branch: `docs/esplorazione-algoritmo-ui`

Sguardo è una tastiera per macOS comandata con gli occhi via webcam RGB (Vision / MediaPipe
facoltativo), completamente locale: nessuna rete nel percorso camera→tasto. Questo documento
descrive ciò che è **realmente** nel codice a questo commit, non ciò che è pianificato.

## Architettura implementata

```
webcam (AVCaptureSession, formato 1280×720 fissato post-run, 30 fps, alwaysDiscardsLate)
  → Vision: VNDetectFaceLandmarksRequest [opzionale: VNDetectFaceRectanglesRequest →
     inputFaceObservations, flag sguardo.vision.poseFromRectangles, default OFF]
  → [opzionale] secondo passaggio su crop occhi 320×320 (RefinedLandmarks, flag eyeRefinement)
  → Observation: 12 feature (intercetta, 4 oculari in base media/differenza, 6 posa/box,
     apertura palpebrale) + poseAvailable + eyeGeometry + timestamp ribasato su systemUptime
  → guardie (qualità ≥0.55, età <250 ms, posa misurata == posa del modello, baseline shape)
  → mapping: ridge robusta (Huber, GCV su griglia λ) + superficie residua (gate su punti
     mai visti) + correzione di deriva a trasformazione di similarità (3 ancore)
  → filtro: mediana di 5 + one-euro con derivata smussata
  → magnete a isteresi (pull 0.82, capture 0.55·min(w,h), release 1.05·min(w,h))
  → evidenza di probabilità per riquadro + dwell adattivo (0.55–1.5 s, ×fatica ≤1.45)
  → attivazione → T9/lessico locale → inserimento via Accessibilità (opt-in)
```

Moduli: `GazeCore` (puro, niente AppKit/AVFoundation), `GazeVision` (Vision + ponte C MediaPipe),
`Sguardo` (app), `GazeBench` (sintetico), `GazeReplay` (replay video con manifest).
Macchina a stati centralizzata (`GazeCore/Activity.swift`), 116 check dedicati con 4000 camminate casuali.

## Stato delle funzionalità

**Complete** (tutte verificate dai check e/o da log reali):
- estrazione Vision a 12 colonne con base ortogonale media/differenza (anti-collinearità);
- fit robusto Huber+GCV, pin delle colonne costanti, guardia di stabilità per-sigma (0.30);
- superficie residua con accettazione su 5 punti mai visti; drift check a 3 ancore con
  limiti fisici (scala 0.85–1.15, rotazione ±4.6°, spostamento 0.10);
- filtro mediana5+one-euro, magnete a isteresi, dwell con sblocco per tenuta (1.6×) o zona neutra;
- calibrazione 7×7×30 campioni + verifica indipendente 5 punti + retry regione + verifica compatta;
- pipeline camera con watchdog, ripristino automatico (3 tentativi) e retry manuale raggiungibile;
- replay offline (gaze-replay) e bench sintetico deterministico (gaze-bench);
- lessico italiano 532 parole + T9 + associazioni semantiche locali; logging JSONL per eventi.

**Parziali / dietro flag (default OFF)**:
- posa della testa reale (`sguardo.vision.poseFromRectangles`): contratto di disponibilità
  implementato e testato; la request a due stadi esiste ma il suo beneficio non è misurato
  su persona → non promossa a default (EXP-001);
- tracciatore MediaPipe: ponte C e runtime funzionanti (report: replay EOTT P_01 RMSE 0.2326,
  "segnale insufficiente"), il runtime (102 MB) non è nel bundle né nell'archivio;
- passaggio di raffinamento occhi: attivo per impostazione predefinita ma senza misura
  indipendente recente (ritenuto ipotesi da `HANDOFF-DEEPSEEK.md:41-43`);
- inserimento contestuale (OCR locale della finestra davanti) — solo su richiesta esplicita.

**Mancanti / non verificati su persona**:
- una calibrazione mai superata da una persona reale (bocciata al `worst_hit_rate` 0.37 vs 0.60
  nella sessione 8/12 12:36, con RMSE sotto soglia);
- parole al minuto reali, tasso errori in uso quotidiano, verifica TextEdit end-to-end;
- runner XCTest (serve Xcode completo; con i soli CommandLineTools `swift test` fallisce su
  `import XCTest`) — la copertura vive negli script `check*.sh`.

## Problemi noti e debito tecnico

1. **Calibrazione mai passata su persona** (blocco principale, P0 del mandato). Fatti misurati:
   4/5 fit con GCV al bordo massimo della griglia λ (0.032), inlier 0.41–0.46, worst_hit_rate 0.37.
2. La webcam consegnava 1080p nonostante il preset 720p — corretto in `049fd05` fissando il
   formato dopo `startRunning`; l'effetto sulla latenza reale non è ancora misurato.
3. Le soglie di verifica ("provvisorie" in `README.md:43`) non sono mai state validate su webcam.
4. `Checks/main.swift` duplica parzialmente `Tests/GazeCoreTests` (suite XCTest non eseguibile);
   l'eventuale divergenza è debito di manutenzione.
5. `restart_geometry`: la calibrazione riparte da capo a ogni cambio geometria (7 eventi/30 s
   in un log reale) — comportamento voluto, costo percepito dall'utente da mitigare.
6. Le dimensioni del formato camera sono registrate solo al primo frame: una rinegoziazione
   a runtime (sospensione/ripresa) non viene ri-verificata.
7. MediaPipe ricontrolla il profilo a ogni avvio e non riusa mai il profilo Vision (da design,
   ma significa doppia calibrazione per chi prova entrambi i tracker).

## Feature flag e valori predefiniti

| flag | default | effetto |
|---|---|---|
| `sguardo.vision.poseFromRectangles` | OFF | request a due stadi per la posa reale (EXP-001) |
| `useMediaPipeOnNextLaunch` | OFF | tracciatore MediaPipe al prossimo avvio |
| `SguardoSettings.acceptMultipleFaces` | OFF | accetta il volto più grande invece di rifiutare la scena |
| `SguardoSettings.eyeRefinement` | ON | secondo passaggio Vision su crop occhi |
| `preferences.pursuitPhaseEnabled` | ON | fase di movimento con misurazione saccadica in calibrazione |
| `preferences.preferLargeTargets` | OFF | salta la verifica compatta a tasti piccoli |
| online calibration | OFF | correzione online appresa dalle selezioni confermate |
| snap magnetico | ON (0.82) | isteresi sul tasto |
| aiuto frase (Foundation Models locale) | ON | continuazione frase, solo richiesta esplicita |

## Risultati misurati e limiti

Sintetico (seme fisso, `gaze-bench --all`, riproducibile): filtrato −77% tremore a riposo,
saccade in 6 frame; e2e 27.6/51.9/52.1 s per 3 parole; bias severo 0/3 con 1 selezione
sbagliata (open problem); dwell Monte Carlo 0.993 successo, 0 false attivazioni.
Reali (log 8/12, 1 partecipante, build 202612081226): fit λ=0.032 ×4/5, inlier 0.41–0.46,
RMSE verifica 0.1395, worst 0.193, worst_hit_rate 0.367 → layout `unavailable`;
age_ms 82–240 con consegna 1080p; 7 restart_geometry in 30 s.
Limiti strutturali: pavimento fisiologico ~0.026 (~1°, microsaccadi), errore dominato dal
domanda e dalla deriva non dalla mappatura; profondità da monoculare inutilizzabile (δz ~30 mm
vs 12 mm richiesti). Dettagli e numeri: `docs/LIMITI-DI-PRECISIONE.md`, `docs/experiments/`.
