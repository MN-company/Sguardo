# Fovea contro Sguardo: audit mirato

Data: 8 dicembre 2026. Analisi statica del checkout Fovea `791e08141fb25b890a6548140ae1ba23a5662581` e di Sguardo al commit `3549aad`. Non ho eseguito build, test, webcam o benchmark. Nel working tree Sguardo risultano inoltre modifiche locali a `App.swift`, `Model.swift` e `Settings.swift`; non sono incluse nel confronto del codice committato.

## In breve

**Fovea è oggi più maturo di Sguardo come motore riusabile e runtime affidabile. Non è dimostrato che stimi lo sguardo con più accuratezza e non è un’app per scrivere.** La sua differenza migliore è l’architettura: acquisizione con frame recenti e timestamp, perdita/ripresa camera, stati e latenza espliciti, confini chiari tra motore e UI, test e privacy documentati.

La scelta sensata non è copiare subito il suo regressore o riscrivere Sguardo in Python. Prima si misura Fovea sulla webcam del Mac con lo stesso test di Sguardo. Se passa, si può riusare Fovea come processo locale/SDK e mantenere la UI di composizione di Sguardo.

## Cosa c’è davvero nel codice Fovea

### Pipeline gaze

`features.py` costruisce feature oculari relative alle aperture degli occhi, usa i cinque landmark dell’anello di ciascuna iride e distingue un occhio da due occhi validi. Stima yaw/pitch/roll da sei punti facciali con `solvePnP`, stima l’apertura oculare per blink e include, se il backend le fornisce, le blendshape `eyeLook*`. Il vettore finale contiene 10 valori: bias, coordinate iride, differenze tra occhi, posa e offset blendshape.

La calibrazione predefinita ha 10 cue (centro incluso all’inizio e alla fine), raccoglie 28 campioni per punto, aspetta 12 frame prima di campionare e richiede almeno 12 campioni “buoni” per qualità GOOD. I campioni per target vengono ridotti a una mediana per feature; il mapping è ridge lineare, con intercetta non penalizzata. Il report della calibrazione include leave-one-target-out: utile rispetto all’errore sul training, ma con dieci target dello stesso breve episodio non dimostra accuratezza su un altro giorno o una persona diversa.

Fovea fissa esplicitamente camera/display/formato nei metadati della calibrazione e rifiuta i profili incompatibili. I profili possono essere distinti, ad esempio per occhiali, e sono scelti insieme all’identità del display e della camera.

### Runtime, selezione e recovery

- `CaptureSession` legge la camera su un thread dedicato e consegna al consumatore al massimo il frame più recente; una coda piena non accumula ritardo. Timestamp monotoni, sequence ID e frame scartati sono esposti.
- `ReconnectPolicy` modella perdita persistente e backoff. La webcam può essere selezionata tramite indice, nome o ID stabile dove la piattaforma lo consente. Su macOS l’enumerazione usa AVFoundation come dipendenza opzionale; su Windows la selezione dichiarata è per indice.
- Il frame processor separa `TrackingState`, `GazePoint`, calibrazione, fixation, saccade, blink, target e dwell in eventi NDJSON tipizzati, con timestamp, confidenza e diagnostica. Perdita frame congela il target e azzera il dwell invece di far avanzare una selezione silenziosa.
- `TargetTracker` usa dwell, isteresi, snap limitato, espansione proporzionale all’incertezza dichiarata e pause temporali quando il tracking si perde.
- L’API online accetta una coordinata solo quando l’host la conferma (per esempio un click). Associa la conferma a una feature recente entro 200 ms; mette gli esempi in quarantena, li raggruppa per coerenza, rifà il fit ogni cinque promozioni e conserva al massimo 200 osservazioni. Il nuovo fit è rifiutato se peggiora la loss Huber corrente o supera il limite sulle ancore originali.

### Privacy, dipendenze e verificabilità

Il modello MediaPipe è versionato e verificato tramite SHA-256; l’app non dovrebbe scaricarlo come effetto collaterale dell’avvio camera. La policy dichiara che frame e tracking restano locali, che la rete è usata solo dal comando esplicito di download modello e che i dati online confermati restano nel file calibrazione. Specifica anche che host che leggono stdout sono responsabili della retention.

Il checkout contiene 34 file test e 307 funzioni `test_*`; il conteggio è un inventario del codice, non un test eseguito da me. I test coprono protocollo, dati malformati, profili, filtri, camera, reconnect, temporal events, online calibration e privacy. Il protocollo di benchmark richiede hardware reale, almeno tre macchine, distanze 50/60/75 cm, yaw ±20°, dieci minuti di drift e latenza end-to-end. **Il repository dichiara che non esistono ancora report hardware verificati** e la tabella è vuota.

## Dove Fovea è meglio di Sguardo

1. **Gestione dell’arrivo dei frame:** timestamps, latest-frame, contatore dropped, stato perdita camera e reconnect. Questo aiuta a scoprire che il cursore instabile viene da frame vecchi/latenza invece di attribuirlo al filtro.
2. **Interfaccia tra tracking e app:** gli eventi tipizzati e il boundary NDJSON permettono di rimpiazzare il motore senza riscrivere la UI; Sguardo lega ancora in larga parte acquisizione, selezione e UX dentro il processo Swift.
3. **Calibrazioni utilizzabili nel tempo:** identità per camera/display/frame e profili, invece di trattare un fit come universalmente valido.
4. **Adattamento online prudente:** usa feedback host esplicito e un guard transactionale; non impara dalla propria predizione come se fosse ground truth.
5. **Test e operatività:** il volume e la copertura dei test, le guide benchmark e la privacy sono molto più completi. Il protocollo separa latenza modello e latenza dal frame al dato utilizzabile.

Questi sono vantaggi di robustezza e progettazione del runtime, **non** prove di un tracker più preciso.

## Dove Fovea non è migliore o resta incompleto

1. **Nessun vantaggio di accuratezza misurato:** il benchmark dice esplicitamente che manca la validazione live. Senza quella, non si può concludere che farà sparire l’imprecisione/instabilità osservata dall’utente.
2. **Feature e modello più semplici di quanto suggerisca il nome “AI”:** il mapping calibrato è ridge lineare su dieci statistiche, non un nuovo modello addestrato end-to-end sull’immagine dell’occhio. Un `solvePnP` su volto generico e blendshape non garantiscono compensazione posa precisa per questa webcam.
3. **La confidenza è una euristica:** pesi tracking, presenza di entrambi gli occhi, yaw e dispersione recente. Il codice non la calibra contro errori gaze misurati; non va interpretata come probabilità che il punto sia corretto.
4. **Calibrazione più corta ma meno densa:** dieci target e una mediana per target rendono il fit rapido e interpretabile; Sguardo nel branch esaminato usa 50 posizioni e 30 frame per punto. Densità da sola non garantisce qualità, ma Fovea non fornisce nel repository una prova che dieci punti bastino per il layout e per il tuo utente.
5. **Niente prodotto di digitazione:** il controller di puntatore di sistema è dichiarato pianificato. Non c’è la tastiera di Sguardo, il composer contestuale, OCR/screen capture, inserimento nel campo macOS o flusso di proposta/accettazione.
6. **Costo d’integrazione:** Fovea è Python 3.12 e MediaPipe/OpenCV; Sguardo è Swift nativo macOS. Come processo separato richiederebbe packaging del runtime, gestione di permessi camera in un processo child, lifecycle, parsing NDJSON e una sola app proprietaria della camera.
7. **Documentazione non perfettamente allineata al codice:** il README dice che fixation/dwell e target awareness sono pianificati, ma nel checkout `TargetTracker`, `Dwell` e gli eventi di fixation sono già presenti nel core. La parte sicuramente non pronta è il controller desktop/UI di sistema; va separato ciò che è libreria implementata da ciò che è prodotto mancante.

## Strategia concreta

### Fase 1 — valutazione sul Mac, prima d’integrare

Avviare Fovea con la webcam integrata e raccogliere un report secondo il suo protocollo. Ripetere Sguardo con gli stessi bersagli, persona, distanza, risoluzione e condizioni. Un confronto utile deve includere:

- errore mediano, p95 e massimo per target su target tenuti fuori dal fit;
- jitter durante fissazione, errore durante transizioni e drift dopo 10 minuti;
- frame rate effettivo, frame persi, latenza p50/p95 dal timestamp di cattura al gaze event;
- disponibilità del tracking con testa ruotata, occhi chiusi, blink, occhiali e luce reale;
- tempo di setup/calibrazione, selezioni errate e correzioni mentre si digita una frase reale.

La tabella Fovea richiede tre macchine per dichiarare un risultato mantenuto; per la decisione iniziale basta un A/B sulla tua macchina, ma va etichettato come prova personale e non come accuratezza generale. Non pubblicare frames o landmarks per ottenere il report: le metriche derivate bastano.

### Fase 2 — decisione d’integrazione

- Se Fovea migliora stabilità/errore/latency con margine chiaro e non peggiora selezione e digitazione, valutare Fovea come backend locale e Sguardo come UI/composer.
- Se migliora soltanto il lifecycle o i log, portare quei pattern in Swift senza adottare il modello Python.
- Se non migliora i risultati utente, mantenere il motore Sguardo e usare Fovea solo come benchmark/riferimento di architettura.

Non confronterei i due solo con un cursore animato: usare la stessa griglia e anche lo stesso layout a quattro regioni; registrare parole corrette/minuto e attivazioni sbagliate. Per il tuo obiettivo, il criterio finale è completare e correggere un messaggio, non abbassare soltanto l’RMSE.

## Stato e licenza

Fovea è Apache-2.0. Il package Python dichiara `>=3.12,<3.13`; il modello MediaPipe scaricato è verificato e le dipendenze opzionali macOS includono PyObjC AVFoundation. Il progetto è pre-alpha. I risultati numerici pubblicati nel README/BENCHMARKS sono obiettivi e protocollo, non risultati hardware. La prossima decisione dovrebbe essere **eseguire e misurare**, non portare altro codice.
