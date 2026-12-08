# Stato di implementazione del Implementation Pack (ricevuto 8/12/2026)

Riferimento: pacchetto `Sguardo-Implementation.zip` (copia integrale in
`implementation-pack/` dell'archivio di audit). Stato a HEAD `049fd05`.

## Fasi del mandato (AGENT_TASK.md)

| fase | stato | evidenza |
|---|---|---|
| P0 baseline + audit stato | **fatto** (solo parte verificabile offline) | baseline registrata (build/check/composizione/bench, log in `reports/audit-run-*`); audit su 7 log reali: causa blocco calibrazione = worst_hit_rate 0.37 vs 0.60 + GCV al bordo; **prima calibrazione reale: BLOCCATO su persona** |
| P1 acquisizione opt-in locale + replay + diagnostica visuale | parziale | `gaze-replay` esisteva (usato per EOTT); registrazione sessione con crop/landmark/consenso **non iniziata**; i log JSONL esistenti contengono solo eventi numerici |
| P2 Vision riproducibile, posa ≠ zero, jitter/dropout/latenza | **fatto per posa/contratto** | `ffe3828`: `poseAvailable`/`poseMeasured` + guard + flag opt-in; jitter/dropout misurati nei check esistenti; latenza 720p vs 1080p: pin fatto (`049fd05`), misura con volto BLOCCATA |
| P3 MediaPipe a parità di frame | non iniziato in questa iterazione | adapter e replay esistono (RMSE 0.2326 EOTT); confronto paired framework su stessi frame non eseguito |
| P4 port SaccadeJS | non iniziato | richiede tarball+pesi verificati (licenza MIT codice); nessun asset scaricato |
| P5 calibrazione 9/13/25/50 + ablation | non iniziato (richiede sessioni reali) | griglia 50 punti + subset 5 implementata; confronto durate BLOCCATO su persona |
| P6 UI shadow mode + trial probabilistico | parziale (preesistente) | evidenza di probabilità per riquadro + SystemOne esistono e sono testati nel bench; shadow-mode senza inserimento **non** implementato come modalità separata |
| P7 FAZE/L2CS/ETH-XGaze | correttamente non iniziato | licenze pesi: research-only/uncerte (`docs/05-fonti.md`) |

## Ticket (docs/04-implementazione.md)

| ID | stato | note |
|---|---|---|
| T01 snapshot/clock | ereditato (baseline + probe PTS) | `age` ribasato su systemUptime verificato; log missing/zero separati esistono |
| T02 registratore/replay | parziale | replay sì; registratore con consenso no |
| T03 MediaPipe adapter | ereditato | funzionante, fuori bundle; 478 landmark non verificati in questa iterazione |
| T04 ONNX probe e crop | non iniziato | nessun asset ONNX scaricato (nessuna rete) |
| T05 embedding map | non iniziato | dipende da T04 |
| T06 comparatore | ereditato+parziale | benchmark paired di riferimento eseguito su sintetico; esperimento griglia λ = risultato negativo documentato (EXP-001) |
| T07 selezione probabilistica | ereditato | evidenza+dwell testati (bench Monte Carlo); shadow mode no |
| T08 stress e lockbox | BLOCCATO | richiede sessioni reali |
| T09 calibrazione ridotta | BLOCCATO | richiede sessioni reali (griglia 9/13/25 non implementata come flusso) |
| T10 follow-up research | correttamente non iniziato | gate: solo se i tracker precedenti non bastano |

## Interventi di questa iterazione (nuovi)

| intervento | commit | test | stato |
|---|---|---|---|
| contratto disponibilità posa (assente ≠ zero) | `ffe3828` | +6 check core, gate composizione bidirezionale | **verificato offline** |
| guard frame/modello + `poseRefusedFrames` | `ffe3828` | composizione | **verificato offline** |
| posa reale a due stadi (rettangoli→landmark) | `ffe3828` | build; beneficio **non misurato su persona** | flag OFF, BLOCCATO |
| pin formato 1280×720 post-startRunning | `049fd05` | probe rate consegna 30.0–30.3 fps; latenza con volto BLOCCATA | verificato parziale |
| estensione griglia λ | — | sintetico: delta 0.0000 → **scartato** | risultato negativo registrato |

## Probe di misura inclusi

`docs/experiments/probes/`: probe Vision revision/contratto, probe formati/fps camera,
probe costo per formato (senza volto: non usato per decisioni), esperimento griglia λ.
Istruzioni di ricostruzione nel README della cartella; sono script a sé, non parte dell'app.
