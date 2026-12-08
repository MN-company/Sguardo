# Sguardo — iterazione indipendente P0/P1 (8 dicembre 2026)

Base ricevuta: ZIP Full Audit, HEAD dichiarato `049fd05`. Modifiche locali a sorgenti; non un nuovo commit Git. I documenti e i log originali descrivono quella baseline, non la build qui consegnata. Questo file prevale in caso di divergenza.

## Modifiche

- **Ablation:** posa selezionata tramite `FeatureLayout.poseIndices`, anziché `suffix(6)`. Modelli separati occhi, occhi+palpebre, posa, combinato; base media/differenza coerente per modelli oculari ridotti. Gate esistente non allentato. I log includono anche `eyes_eyelid_rmse`.
- **Robust fit:** IRLS combina peso di acquisizione e Huber ad ogni iterazione; rifiuta pesi non finiti/fuori range e meno di 9 campioni con peso positivo. Statistica Huber sugli errori finali, indipendente dal peso di acquisizione. GCV/DOF ricalcolati dopo il refit quando disponibili. Soglie invariate.
- **Posa:** raccolta con modalità di disponibilità bloccata per tutta la sessione; righe e metadati verificati prima del fit. MediaPipe marca `poseAvailable=true` solo in caso di esito positivo del ponte C, che già richiede trasformazione facciale e feature finite. `quality=1` rimane un indicatore binario di successo, non una confidenza calibrata. Posa non disponibile rifiutata se incompatibile durante movimento e tracking.
- **Spread:** conserva la dispersione originale per fissazione, anche quando il peso è saturato. Aggiorna il valore nel retry. Baseline e anchor points derivati soltanto dalle righe effettivamente usate nel fit.
- **Flusso:** il retry del punto anomalo conserva la fase di movimento; rimossa la default argument ambigua. I fallimenti del fit chiudono la calibrazione prima di pianificare il retry, evitando `beginCalibration` rifiutato su attività già aperta.
- **Validazione:** 5 bersagli nuovi per selezionare la superficie residua; soltanto dopo si esegue la verifica finale su bersagli distinti, con la stessa trasformazione fissa (gain + campo) usata live. Nessun tuning della superficie sui bersagli finali. Il campo è rifiutato se il lattice contiene fissazioni scartate, evitando di reintrodurle. Separati training RMSE e RMSE finale nei log. `Calibration.error` conserva l'errore finale per i consumatori esistenti (incertezza, UI, store).
- **Persistenza:** profilo v10; gain e training RMSE salvati e ripristinati. Vecchi profili v9 identificati ma non caricati: non garantivano che la trasformazione persistita fosse quella validata. Il file v9 non viene sovrascritto. Ricalibrazione richiesta. Gain invariato nella formula rispetto al progetto precedente; non applicato quando il risultato di movimento non è valido. Il ritardo da saccadi non viene più attribuito unicamente alla webcam.
- **Acquisizione:** mailbox single-slot tra callback camera e MainActor. Massimo un task pendente di consegna; nuovi risultati sostituiscono quello pendente. Log di coalescing, tempi capture-age, callback processing e capture-to-delivery. Corretto segno di `age_ms`. Non è ancora una misura di latenza ottica end-to-end o rendering, né una garanzia di FPS migliori.

## Verifiche svolte qui (Linux x86_64, Swift 6.2.1)

| Verifica | Baseline | Iterazione |
|---|---:|---:|
| Core numerico/algoritmico | 307 | 321 pass |
| Macchina a stati | storico 116 | 116 pass (4000 random walks) |
| Parse Swift dei file app/tracker modificati e driver Composition | — | pass |
| Build macOS / Composition / webcam | storico nel pacchetto | non eseguiti |
| Benchmark completo e inferenza MediaPipe | storico nel pacchetto | non rieseguiti |

Il runner `scripts/check-core-linux.sh` copia i file in una directory temporanea, usa `CGPoint`/`CGRect` di Foundation e uno shim per il solo enum `CGImagePropertyOrientation`, e compila i veri sorgenti GazeCore con le suite. Lo shim non entra nei sorgenti dell'app. Il parse non equivale a type-check o build macOS. Nuovi test: 9 P0 e 5 mailbox; i test di composizione aggiornati non sono stati eseguiti in questo ambiente. I risultati numerici non dimostrano maggiore precisione sulla persona.

## Prova sul Mac (prima di installare)

Estrarre l'archivio in una directory separata. Non sovrascrivere il checkout funzionante. Da terminale, entrare nella directory `Sguardo-Full-Audit` estratta:

```sh
swift build
./scripts/check.sh
./scripts/check-composition.sh
swift run -c release gaze-bench --all
```

Se tutte le verifiche passano, installare con `./scripts/build-app.sh` (come da README) e aprire `~/Applications/Sguardo.app`. Questo sovrascrive il bundle installato: mantenere una copia di quello precedente per rollback. Non cambiare il bundle identifier. Il profilo v10 richiede una nuova calibrazione. La fase di selezione aggiunge cinque fissazioni (~8–10 secondi nominali, da misurare). Il flag posa Vision rimane OFF; testare prima Vision con configurazione identica alla baseline, poi confronto con posa attiva (`defaults write local.sguardo.prototype sguardo.vision.poseFromRectangles -bool true`, riavvio). Non cambiare più variabili insieme. Per tornare OFF usare `-bool false`.

Raccogliere almeno due sessioni per condizione (alternare ordine), con `fit_conditioning`, `collection_quality`, `residual_field`, `validation_result`, `frame_timing`, `coalesced_frames`. Il logging detail è opt-in. Non abbassare il gate di copertura 0.60 per far risultare superata una prova. Confrontare anche astensioni, attivazioni sbagliate e tempo reale di calibrazione. La verifica finale interna resta sulla stessa sessione; per una valutazione scientifica servono prove indipendenti in altre sessioni. Retry del punto debole e verifica compatta rimangono nel protocollo operativo e non sostituiscono una valutazione indipendente.

## Aperto (prossimo passo)

- Build e suite macOS; verificare flusso retry→movimento→selezione→verifica, cambio posa durante raccolta, persistenza v10. Se il nuovo campo non migliora la verifica finale, non deve attivare la tastiera sulla base dei dati di selezione: la build richiede ricalibrazione. Un fallback separatamente validato è ancora da studiare.
- Replay paired di frame reali: cattura opt-in con metadati e privacy, nessun invio remoto. L'archivio conserva il replay precedente ma non introduce un registratore completo.
- Separare feature scaling e robust regression, confronto QR/SVD e calibrazione progressiva. Non sono implementati qui.
- Saccade.js/ONNX, confidence calibrata, inferenza neurale appearance-based: non implementati. MediaPipe runtime dylib assente nell'input; non inventato o scaricato. Non promossi tracker/flag sperimentali.
- Identificatori di generazione e timing rendering, stima statistica dell'incertezza, correzione di gain centrata: da verificare. Mailbox limita la coda, non risolve il ritardo interno dell'acquisizione o della webcam.

## Artefatti

`reports/continuation/` contiene i risultati generati in questa iterazione; `git-evidence/continuation-vs-049fd05.patch` contiene il diff dei sorgenti, dei test e del runner. La cronologia/bundle Git originale e `graphify-out` non sono stati rigenerati e rappresentano la baseline. Tutte le modifiche sono contenute anche nei file sorgente completi.
