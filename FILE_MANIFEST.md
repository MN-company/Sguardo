# FILE_MANIFEST — Sguardo-Full-Audit

Generato: 2026-12-08 · HEAD `beb9cc2` · baseline `23e645a`

## Contenuto alla radice

| file | funzione |
|---|---|
| `PROJECT_STATUS.md` | architettura reale, funzionalità complete/parziali/mancanti, debito, flag, misure |
| `METRICS.md` | baseline vs corrente, separazione rigorosa [S] sintetico / [R] reale, negativi |
| `REVIEW_REQUEST.md` | decisioni da rivalutare, problemi aperti, ipotesi H1–H5, punti critici per l'audit |
| `FILE_MANIFEST.md` | questo documento |
| `README.md`, `Package.swift`, `.gitignore` | descrizione progetto, manifest SwiftPM, esclusioni di repo |
| `AGENTS.md`, `mcp.json`, `.ori/` | configurazioni di tooling locale (senza credenziali: contengono solo percorsi) |

## Codice sorgente (completo, nessuna omissione)

| percorso | funzione |
|---|---|
| `Sources/GazeCore/` (22 file) | logica pura: fit robusto+GCV, residui, drift, filtro, magnete, dwell, Activity, lessico |
| `Sources/GazeVision/` (3 file) | estrazione Vision (landmarks, refine, ponte MediaPipe) |
| `Sources/Sguardo/` (22 file) | app: camera, model, flussi calibrazione/keyboard, store, log |
| `Sources/GazeBench/main.swift` | banco sintetico deterministico |
| `Sources/GazeReplay/Replay.swift` | replay video con manifest |
| `Sources/CMediaPipe/` | ponte C verso MediaPipe Tasks + header vendor (Apache-2.0) |

## Test e verifiche

| percorso | funzione |
|---|---|
| `Checks/main.swift` | 307 asserzioni core (riferimento numerico in PROJECT_STATUS) |
| `Checks/activity/main.swift` | 116 asserzioni macchina a stati + fuzzer 4000 camminate |
| `Checks/Composition/main.swift` | 2 flussi end-to-end (demo + gaze sintetico con gate dropout/posa/deriva) |
| `Tests/GazeCoreTests/CoreTests.swift` | suite XCTest (richiede Xcode completo; NON eseguibile nell'ambiente — vedi METRICS) |
| `scripts/check.sh`, `scripts/check-composition.sh`, `scripts/pre-commit`, `scripts/build-app.sh` | suite e hook |

## Modelli ML e runtime

| percorso | funzione |
|---|---|
| `runtime/mediapipe/face_landmarker.task` | modello Face Landmarker (SHA256 `64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff`) |
| `runtime/mediapipe/LICENSE` | Apache-2.0 (notifica per il modello e il runtime) |

## Benchmark, esperimenti, probe, log reali

| percorso | funzione |
|---|---|
| `docs/experiments/EXP-001-pose-availability.md` | esperimento posa: ipotesi, test-prima, risultato, procedure, esito negativo griglia λ |
| `docs/experiments/EXP-002-camera-format-pin.md` | esperimento formato camera: probe, ordine del pin, gate reale bloccato |
| `docs/experiments/IMPLEMENTATION-STATUS.md` | matrice P0–P7 e T01–T10 del pack ricevuto → stato reale |
| `docs/experiments/probes/*.swift` + `README.md` | probe eseguiti (Vision revision, inventario camera, fps, costo formato, griglia λ) |
| `docs/experiments/` + `docs/*.md` | tutta la documentazione tecnica del progetto (limiti, roadmap, audit, esplorazioni) |
| `reports/` | risultati sperimentali archiviati del progetto (EOTT replay, bench, sweep filtro, comparativa tracker) |
| `reports/audit-run-checks.txt` ecc. | **output integrali di oggi** di build/check/composizione/bench/swift-test |
| `real-logs/sguardo-session-*.jsonl` (16) | log reali di sessione 7–8/12: **solo eventi numerici**, verificati privi di immagini/landmark/testo/nomi (inventario campi in METRICS) |
| `real-logs/sguardo-stats.jsonl` | log statistiche (stesso formato) |

## Git

| percorso | funzione |
|---|---|
| `git-evidence/last-30-commits.txt` | ultimi 30 commit (messaggi completi) |
| `git-evidence/last-30-commits-with-diffs.patch` | ultimi 30 commit con diff |
| `git-evidence/diff-vs-baseline-23e645a.patch` (+`-stat`) | diff completo baseline → HEAD |
| `git-evidence/repository.bundle` | bundle Git dell'HEAD: `git clone repository.bundle repo` per la cronologia completa |

## Implementation Pack ricevuto

| percorso | funzione |
|---|---|
| `implementation-pack/` | copia **integrale e inalterata** di `Sguardo-Implementation.zip` (AGENT_TASK, docs 00–05, examples, tests, config) — lo stato di implementazione è in `docs/experiments/IMPLEMENTATION-STATUS.md` |

## Grafo delle dipendenze (Graphify)

| percorso | funzione |
|---|---|
| `graphify-out/graph.json`, `GRAPH_REPORT.md`, `manifest.json` | grafo del codice aggiornato a HEAD (`graphify update .` è AST-only); ricostruibile con `graphify update .` |

## Esclusioni (con motivazione)

| escluso | motivo |
|---|---|
| `.build/`, `*.o`, `*.swiftmodule` | artefatti di compilazione riproducibili (~690 MB) |
| `runtime/mediapipe/libmediapipe.dylib` (102 MB) | dipendenza binaria scaricabile (MediaPipe 1.3.0); istruzioni e licenza incluse |
| `graphify-out/cache/`, `graph.html`, grafici | ricostruibili con `graphify update .` |
| `~/Library/Application Support/Sguardo/*` (calibrazioni personali, modello personale) | dati personali dell'utente (coef. calibrazione, tremore/dwell appresi): esclusi senza autorizzazione esplicita |
| `.git/` (directory) | sostituito da `git-evidence/` (più compatto e sufficiente all'audit); la cronologia completa è nel bundle |
| metadati autore nei commit (`Paolo Gobber <gobberpaolo29@…>`) | mantenuti di proposito: la richiesta include gli ultimi 30 commit, e l'attribuzione è parte della cronologia richiesta; segnalato qui in trasparenza |
| percorsi `/Users/mnbrain/...` in docs/reports | percorsi locali citati dai documenti del progetto stesso (audit, procedure): non identificano terzi, lasciati intatti per non alterare il materiale di audit |
| `.DS_Store`, `__pycache__`, `*.pyc` | detriti di sistema |
| `webm/mp4` del dataset EOTT | mai presenti su disco (archivio pubblico 21 GB; procedure di ricostruzione in `reports/EOTT.md`) |
