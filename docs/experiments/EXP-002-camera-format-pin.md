# EXP-002 — Formato camera esplicito: la 720p promessa non era consegnata

Data: 2026-12-08 · SHA di partenza: `ffe3828` · branch: `docs/esplorazione-algoritmo-ui`

## Ipotesi

I log reali di tutte le 7 sessioni dell'8/12 mostrano `stream_started` con `width: 1920,
height: 1080` nonostante `attach` imposti `sessionPreset = .hd1280x720` (commento: "720p, non
1080p … 1080p non lascia spazio al passaggio di raffinamento"). Verifica con probe AVFoundation
su questo Mac (Fotocamera HD FaceTime):

- il dispositivo **ha** un formato 1280×720 (15–30 fps, inventario formati);
- sotto preset `.hd1280x720` il formato attivo selezionato è **1920×1080** e i buffer
  consegnati sono 1920×1080 a 30.0 fps;
- `activeFormat = 1280x720` impostato **prima** dell'input o prima di `startRunning` viene
  rinegotiato: il readback torna 1920×1080;
- `activeFormat` impostato **dopo** `startRunning` (con `activeVideo{Min,Max}FrameDuration`
  a 1/30 s) tiene: readback 1280×720, buffer consegnati **1280×720**, 30.2 fps.

## Modifica (una variabile: il pin del formato)

`Camera.pinPreferredFormat(_:)` — chiamato in `configure()` subito dopo `session.startRunning()`,
con fallback silenzioso al comportamento del preset (`format_pin_failed`/`format_pin_missing`
nel log; le dimensioni reali sono comunque registrate dal primo `stream_started`). Nessun
cambiamento a soglie, filtri o mappatura.

## Verifica

- `swift build`, `check.sh` (307+116), `check-composition.sh` (2 flussi PASS),
  `gaze-bench --all` invariato.
- Rate di consegna misurato: 30.0–30.3 fps in tutte le configurazioni → nessun cambio di
  cadenza; cambia solo la dimensione dei buffer (2,25× meno pixel per Vision).
- **Gate reale BLOCCATO**: il costo Vision con volto a 720p vs 1080p (atteso ~10–16 ms vs
  22–65 ms, misure precedenti del progetto) richiede una persona davanti alla webcam.
  Prossima sessione reale: confrontare `median_delay_ms`/`p95_delay_ms` in
  `tracking_summary` e `age_ms` in `stream_started` prima/dopo.

## Rischi e rollback

- Se il formato 720p peggiorasse la qualità dei landmark oculari (meno pixel sull'iride: il
  passaggio di raffinamento ricampa comunque la ROI), il confronto paired `collection_quality`
  e `validation_result` della prossima sessione lo dirà; rollback = rimuovere la chiamata
  `pinPreferredFormat(device)` (un punto), il comportamento torna al preset.
