# METRICS — baseline `23e645a` vs corrente `049fd05`

Convenzione: **[S] = sintetico** (banco a seme fisso, nessuna inferenza reale, nessuna persona);
**[R] = reale** (log di sessioni su questo Mac, 1 partecipante, nessun ground truth indipendente
dello sguardo). Un numero [S] non è una percentuale di accuratezza umana.

## Test di regressione (comandi, non metriche)

| suite | baseline | corrente |
|---|---|---|
| `./scripts/check.sh` (asserzioni core) | 301 | **307** (+6 contratto posa) |
| activity machine | 116 (+4000 camminate) | 116 (+4000 camminate) |
| `check-composition.sh` | 2 flussi PASS | 2 flussi PASS (+gate posa in entrambe le direzioni) |
| `swift run -c release gaze-bench --all` | vedi [S] sotto | **identico valore per valore** |
| `swift test` (XCTest) | fallito: niente Xcode | fallito: identico motivo (`no such module 'XCTest'`) |
| `swift build` | OK | OK |

Log integrali dell'esecuzione di oggi: `reports/audit-run-checks.txt`,
`reports/audit-run-composition.txt`, `reports/audit-run-bench.txt`, `reports/audit-run-swift-test.txt`.

## Bench sintetico [S] — invariato fra baseline e corrente

| scenario | RMSE raw | RMSE filtrato | regione corretta |
|---|---|---|---|
| jitter | 0.0837 | 0.0350 | 1.000 |
| bias | 0.1232 | 0.1204 | 1.000 |
| drift | 0.1193 | 0.1127 | 1.000 |
| combined | 0.1781 | 0.1600 | 0.941 |

| e2e [S] | parole | secondi | WPM | attivazioni errate |
|---|---|---|---|---|
| clean_compact | 3/3 | 27.6 | 6.52 | 0 |
| jitter_spacious | 3/3 | 51.9 | 3.47 | 0 |
| bias_spacious | 3/3 | 52.1 | 3.45 | 0 |
| severe_bias_spacious | **0/3** | 1.9 | 0 | **1** (regressione nota, aperta) |
| midas_touch 60 s | 0/0 | 60 | — | 0 false attivazioni |

Monte Carlo dwell [S]: 5000 prove, accuratezza held-out 0.950, Brier 0.046;
baseline_dwell 0.993 successo / 2.047 s media, system1_hybrid 0.994 / 1.959 s, 0 false.

## Reali [R] — sessioni dell'8/12 (build 202612081226, Vision, 1 partecipante)

| metrica | valore misurato | fonte |
|---|---|---|
| risoluzione consegnata (prima di `049fd05`) | 1920×1080 in 7/7 sessioni (non la 720p voluta) | `stream_started` |
| fps di consegna (probe, nessun volto) | 30.0–30.3 in ogni configurazione | probe AVFoundation |
| age_ms alla prima consegna | 82–240 ms | `stream_started` |
| fit GCV λ | **0.032 = bordo massimo** in 4/5 fit | `fit_conditioning` |
| inlier fraction | 0.41–0.46 | `fit_conditioning` |
| sigma_amplification | 0.132–0.157 (limite 0.30) | `fit_conditioning` |
| verifica: RMSE | 0.1395 (soglia 0.20) | `validation_result` |
| verifica: worst point | 0.1927 (soglia 0.28) | `validation_result` |
| verifica: worst jitter | 0.0466 | `validation_result` |
| **worst_hit_rate** | **0.367 vs 0.60 richiesto → layout `unavailable`** | `validation_result` |
| superficie residua | rifiutata (−1 punto su 5 peggiora 0.013) | `residual_field` |
| restart_geometry | 7 eventi in 30 s durante una calibrazione | log |
| fase di movimento (ultima sessione) | non raggiunta (5 refit + retry outlier prima) | log |
| `saccade_result` (sessione 10:15) | frames_seen 0, samples 0 (bug fit-prima-del-movimento, corretto in `8740911`) | log |

## Cosa è cambiato davvero fra baseline e corrente

1. **Contratto di posa** (`ffe3828`): "posa non misurata" non è più "posa zero". Sei asserzioni
   nuove; il frame in disaccordo col modello viene rifiutato con motivo (contatore
   `poseRefusedFrames`). Nessuna soglia della tastiera cambiata.
2. **Formato camera** (`049fd05`): 720p effettivo invece di 1080p (fissato dopo `startRunning`;
   ordine verificato con probe). Effetto atteso sulla latenza Vision **non ancora misurato**
   (serve persona): nessun numero nuovo rivendicato.
3. **Griglia λ**: testata l'estensione oltre 0.032 su sintetico [S] (30 seed × 3 contaminazioni,
   fit di produzione): delta RMSE 0.0000, GCV mai al bordo sul banco → **nessuna modifica
   conservata** (risultato negativo, EXP-001 §esperimento collegato).

## Risultati negativi da tenere presenti (storicamente misurati, in `docs/`)

- Kalman: perde contro one-euro al rumore reale del soggetto 2 (0.2186 vs 0.2049) [R-replay].
- Predizione di traiettoria 1 frame avanti: 0.0140 → 0.1561 (11× peggiore) [S].
- Fusione binoculare upstream: +0.25% (X, corr 0.99) su 1839 frame [R-replay].
- OpenCV/framework integrato: +52 MB binario, guadagno fusione 0.7% [S].
- RBF alla MacGaze: guadagno zero (2.42% → 2.42%) [R-replay].
- Superficie cubica su calibrazione pulita: peggiora 3–7%, per questo c'è il gate [S].
- EOTT P_01 (replay, 1 partecipante): occhi+posa RMSE 0.3609; ridge debole esplorativa 0.2447,
  oltre la soglia layout → segnale insufficiente, non promosso [R-replay].
