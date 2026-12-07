# Confronto del codice: Sguardo e quattro repository

Data: 8 dicembre 2026. Revisione statica dei checkout pubblici shallow, senza eseguire le app o accedere alla webcam.

## Snapshot esaminati

| Progetto | Commit esaminato | Licenza presente | Ambito reale nel codice |
|---|---|---|---|
| [GazeType](https://github.com/Eddiegah/GazeType) | `cd8a851cf7397717a38ae45f46cf5a76c71cd0cc` | MIT | Tastiera dwell standalone, dichiarata Windows |
| [NodBoard](https://github.com/Saipetasujatha/NodBoard) | `d59bc546d3d218006ef207a07cfee81805984ab5` | Nessun file LICENSE nel checkout; README dichiara MIT | Tastiera dwell standalone, README dichiara Windows/macOS/Linux |
| [Sightline](https://github.com/abhayymishraa/sightline) | `c815698ddddb933cee2df3006eb54ef1b2664233` | MIT | Scelta di schermo/finestra tramite orientamento del capo; non è una tastiera gaze |
| [Fovea](https://github.com/Wega-Labs/fovea) | `791e08141fb25b890a6548140ae1ba23a5662581` | Apache-2.0 | Motore gaze e protocollo eventi multipiattaforma; il controller desktop è dichiarato pianificato |
| Sguardo | `3549aad` su `docs/esplorazione-algoritmo-ui` | Verificare il file LICENSE alla distribuzione | App macOS di composizione testuale gaze; il branch contiene codice successivo a `main` (`6a12f0b`) |

Gli hash fissano il codice effettivamente letto: i branch upstream possono cambiare. L’assenza di `LICENSE` in NodBoard non prova quale licenza volesse applicare l’autore; finché non viene chiarita, non copiare né distribuire quel codice.

## Cosa fa meglio ciascun progetto

### GazeType — tastiera pronta e pipeline semplice

- Collega webcam, Face Mesh, regressore e tastiera dwell in un percorso diretto; non richiede un protocollo host o un modello runtime separato.
- Estrae feature dell’iride relative a larghezza/altezza degli occhi, usa 16 punti e conserva i campioni per addestrare un Gradient Boosting multi-output.
- Ha UI full-screen, tastiera QWERTY, indicatore dwell, backspace/spazio/cancella e ricalibrazione.

**Limiti emersi dal codice:** `calibration.py` stampa l’errore sullo stesso insieme usato per il fit, quindi quel numero non misura generalizzazione; la soglia d’outlier è calcolata per singolo punto con z-score; la testa viene soprattutto controllata come “si è spostata”, non usata come feature di compensazione continua. `main.py` fissa la cattura a 640×480 e `README` dichiara Windows. L’asserzione README “1–3 larghezze di tasto” non è accompagnata da un protocollo o da risultati riproducibili nel repository. L’app digita nel proprio buffer, non inserisce testo nel campo attivo di un’altra app.

**Rispetto a Sguardo:** meglio come demo end-to-end immediata con UI di tastiera già visibile. Non è una base più convincente per precisione verificata, macOS o composizione contestuale.

### NodBoard — più funzioni di digitazione e personalizzazione

- Abbina tastiera virtuale, dwell, suggerimenti di parola, profili, cronologia personale, undo/redo, esportazione testo, heatmap e sintesi vocale.
- Il suggeritore usa frequenze e n-grammi/cronologia; è un aiuto di completamento locale, non una comprensione semantica della finestra corrente.
- Calibra nove punti con 30 campioni per punto e regressione polinomiale di secondo grado. Ha controlli di configurazione e un flusso di tastiera più ricco di GazeType.

**Limiti emersi dal codice:** `gaze_engine.py` inizialmente usa la media grezza delle coordinate delle iridi normalizzate nel fotogramma come stima gaze; è la calibrazione a doverla trasformare in coordinate schermo. Il README promette compatibilità multipiattaforma, ma nel checkout non c’è evidenza di esecuzioni o misure per quei sistemi. I suggerimenti dipendono da frequenze e cronologia, non dallo screenshot o dal contenuto accessibile dell’app in uso. Il README dichiara MIT ma il checkout esaminato non contiene un file di licenza: chiarire prima di riutilizzare codice.

**Rispetto a Sguardo:** meglio per quantità di funzioni già raccolte attorno alla digitazione (undo, profili, TTS, frequenze); meno forte sul modello gaze e sulla direzione di scrittura contestuale originale dell’utente. Molte feature dichiarate non equivalgono a una prova di usabilità.

### Sightline — integrazione nativa macOS e gestione multi-schermo

- È il confronto più utile per l’integrazione desktop Mac: Swift nativo, AVFoundation, Vision, scelta fotocamera e uso delle API Accessibility per portare in primo piano la finestra/pane appropriato.
- La webcam è acquisita a 720p ma elaborata a 15 fps. Combina yaw/pitch e posizione del volto, pupilla relativa all’apertura dell’occhio, filtro 1€, mediana breve e compensazione della distanza.
- Calibra ogni display, mette punti vicino ai bordi condivisi, aggiunge una fase “solo occhi”, rifiuta schermi che la camera non distingue e applica isteresi/ritardo nella selezione. Dopo una digitazione, trattiene il focus per ridurre i cambi finestra indesiderati.
- Apprende da click dell’utente, con limiti e controllo delle mancate corrispondenze.

**Precisazione importante:** la funzione principale non stima con precisione il punto dell’iride sullo schermo per selezionare tasti. Usa soprattutto l’orientamento del capo per scegliere monitor e finestre; la regressione di pupilla è un aiuto al cambio schermo. Non offre una tastiera per comporre testo.

**Rispetto a Sguardo:** meglio nella gestione Mac di camera/display, focus multi-finestra e hysteresis del contesto. È un riferimento concreto per selezionare esplicitamente la finestra sorgente/destinazione; non sostituisce il tracker per la tastiera.

### Fovea — qualità d’ingegneria del motore e confini tra input e UI

- Separa acquisizione, feature, calibrazione, filtro, eventi e host. Un processo di cattura dedicato consegna il frame più recente, scarta i frame arretrati e conta quelli persi; evita che una coda faccia aumentare il ritardo.
- Usa landmark relativi all’apertura dell’occhio, entrambe le iridi, stima della posa 3D, qualità tracking/blink e, quando disponibili, blendshape di sguardo. Restituisce punto normalizzato, confidenza, stato tracking, timestamp e latenza.
- Calibra su 10 punti, conserva campioni robusti/mediane e metadati display-camera-risoluzione; profili separati impediscono di riusare alla cieca una calibrazione incompatibile.
- Ha un protocollo NDJSON tipizzato con eventi separati per tracking perso, calibrazione, gaze point, fixation, dwell e diagnostica. Include benchmark guidato, replay/fixture sintetiche, test di lifecycle camera, protocollo, regressione online e privacy.
- L’adattamento online richiede osservazioni esplicite dell’host (per esempio un click confermato), mantiene ancore e buffer limitato, e usa quarantine/refit invece di aggiornare a ogni predizione.
- Il modello MediaPipe è versionato e verificato via SHA-256; l’app non scarica il modello implicitamente all’avvio. La policy di privacy dichiara trattamento locale e nessuna telemetria.

**Limiti dichiarati dagli autori:** Fovea è pre-alpha; non pubblica ancora risultati di benchmark hardware validati. Il controllo del puntatore di sistema e l’app desktop di riferimento sono pianificati, non una funzione pronta. I numerosi test dimostrano solidità del software deterministico, non accuratezza o comfort su persone reali.

**Rispetto a Sguardo:** è nettamente avanti nella separazione motore/host, gestione camera, contratto eventi, profili/identità calibrazione, verifiche d’input e privacy/documentazione. È una base architetturale più matura per riusare il gaze come servizio/API. Non risolve la UX di digitazione contestuale e non ha ancora dimostrato tracking migliore su webcam reali.

## Sguardo alla luce del confronto

Il branch corrente di Sguardo investe più degli altri nella calibrazione densa (7×7 più neutral, 30 campioni richiesti per punto), nella tastiera e nel flusso di composizione. Il core Swift ha filtro mediana/One-Euro, selezione probabilistica e un fallback per aree; i report contengono replay su due partecipanti EOTT, non una validazione hardware della webcam del Mac. La calibrazione densa ha un costo pratico elevato: a 50 punti, anche un secondo pieno di campioni più 0,6 s di assestamento per punto porta già a circa 80 secondi, senza contare transizioni e retry.

Il confronto dei report esistenti in `CONFRONTO-TRACKER.md`, `EOTT.md` e `BLAZEGAZE.md` è onesto nell’evidenziare dataset ridotti, leakage dei parametri esplorativi e differenza tra replay e latenza live. Questo è un punto a favore di Sguardo rispetto ai README dei due prototipi-keyboard, che fanno affermazioni d’accuratezza senza benchmark riproducibili. Ma i replay EOTT non rispondono ancora alla domanda dell’utente: “riesco a scrivere stabilmente con la mia camera?”.

## Lezioni da applicare prima di riscrivere il tracker

1. **Non portare subito un modello alternativo.** Fovea ha il miglior confine riusabile (motore + eventi), ma va eseguito e misurato sulla stessa macchina prima di decidere se integrare, adattare o mantenere il core nativo.
2. **Separare tre prove:** precisione gaze sullo schermo; selezione affidabile con dwell e Midas Touch; testo scritto davvero dentro ChatGPT/WhatsApp. Una metrica non sostituisce le altre.
3. **Prendere da Fovea il lifecycle/telemetria locale:** latest-frame, timestamp camera, conteggio frame persi, stato tracking e latenza end-to-end; profilo bloccato su display/camera/formato; benchmark con errori per bersaglio, jitter, drift e condizioni documentate.
4. **Prendere da Sightline la selezione del contesto a livello finestra**, senza confonderla con il puntamento di precisione: finestra scelta esplicitamente, focus non rubato durante la digitazione, comportamento multi-monitor con isteresi.
5. **Non importare i regressori di GazeType/NodBoard come “miglioramenti”** senza un confronto held-out: entrambi hanno una base più semplice e i numeri d’accuratezza pubblicati non sono verifiche indipendenti.
6. **Tenere le feature di scrittura separate dal tracking:** NodBoard mostra che cronologia e completamento riducono tocchi, ma la direzione Sguardo richiede bozza dell’utente + contesto della finestra selezionata + suggerimenti accettabili, senza invio automatico.

## Verifiche ancora necessarie

- Questa è un’analisi statica di checkout e documentazione; non ho eseguito i quattro programmi, CI upstream, webcam, o prove su hardware.
- Installare/avviare Fovea e Sightline sul Mac e misurare con protocollo identico; Fovea stessa non pubblica ancora esiti hardware verificati.
- GazeType è dichiarato Windows: non è un confronto eseguibile nativo equivalente sul Mac senza ambiente compatibile.
- Verificare licenza ufficiale NodBoard prima di copiare qualsiasi codice.
- Confrontare una prova pratica con la stessa persona, camera, distanza, risoluzione e task, includendo tempo per scrivere, errori/correzioni, selezioni accidentali, jitter, drift, latenza e setup.
