# Revisione Sguardo dopo l'ultimo intervento DeepSeek

Checkout `/Users/mnbrain/Developer/Sguardo`, 7 dicembre 2026. Confronto con il precedente audit e i report datati. Il progetto è privo di cronologia Git, quindi il delta indica ciò che ora è osservabile nel sorgente, non chi ha scritto ciascuna modifica. Questa revisione lascia le correzioni a DeepSeek. Copertura per componente in fondo.

## Cosa è migliorato e cosa è peggiorato

| Area | Riscontro |
|---|---|
| Acquisizione | Il preset passa da VGA a 720p quando supportato. Il ritaglio Vision riceve geometria facciale reale. Si usa ancora un secondo rilevatore facciale, senza modello dedicato al ritaglio dei soli occhi. Il dato di costo citato nel REPORT è storico. |
| Selezione | Le probabilità sono calcolate sul punto filtrato **prima** dello snap. La vecchia confidenza autoreferenziale è rimossa. Lo snap influisce ancora sulla candidatura e il confronto col secondo tasto usa il margine del vincitore. Il messaggio di riarmo ora indica la fascia neutra. |
| Calibrazione | 13 punti, regressione robusta, schema a 12 feature con palpebra. Stato esplicito di prontezza blocca i tasti se il profilo non è verificato. Il percorso di recupero indicato all’utente rimane in parte irraggiungibile a sguardo bloccato. |
| Copertura | **168** controlli core e **2** composizioni sintetiche superati, contro 104 core al precedente audit. Firma della copia installata verificata, build `202612071720`. Nessun nuovo test con persona o TextEdit. |
| Benchmark | E2E corrente **27,6 / 51,9 / 52,1 s** per 3 parole con segnale pulito / jitter / bias moderato. Audit precedente **27,5 / 52,4 / 52,3 s**. Differenze piccole e policy simulata distinta dal live. Bias 0,30: ancora 0/3 e 1 errore. |
| Replay Vision P01 | RMSE combinato precedente **0,1167**, attuale **0,1174**. Il punto peggiore passa da **0,1929 a 0,1908**. Risultato misto su questo video. Il replay usa Vision base, non il refinement e fit live. Il miglioramento verticale 35,39%→33,41% riportato altrove è una prova diversa. |
| Replay MediaPipe P02 | Eseguito sul video con runtime locale, raggiunge il riepilogo di elaborazione e termina con codice **1** prima delle metriche di validazione. Coerente con il contratto 11/12 individuato nel sorgente. Nessuna calibrazione webcam MediaPipe eseguita. |
| Nuove funzioni | Verifica movimento, riparazioni automatiche, profilo personale, log persistente e Rispondi con OCR/modello locale. Hanno introdotto problemi di instradamento, rollback, scelta finestra e privacy che incidono più dei piccoli guadagni del benchmark. |

## Riscontri prioritari

Riferimenti relativi al checkout. **Codice** indica una conseguenza deterministica del percorso sorgente. **Rischio da misurare** indica impatto ancora da riprodurre sulle condizioni reali.

| ID | Priorità | Prova e impatto | Accettazione della futura correzione |
|---|---|---|---|
| A1 | P0 | **Codice.** MediaPipe produce 11 feature in `IrisLandmarks.swift:43` e `SGIris.c:106,149`. Il fit riceve penalità da `FeatureLayout` a 12 colonne in `CalibrationFlow.swift:171`. `Core.swift:164` rifiuta lunghezze diverse, quindi la calibrazione riparte. `CalibrationComparison.swift:28` respinge anche il replay MediaPipe. | Eseguire fit, verifica, replay, salvataggio e reload per entrambi i tracker con fixture dei rispettivi estrattori. Contratto esplicito per schema e semantica della palpebra. Un’assenza di feature non vale una misura reale. Conservare separazione dei profili. |
| A2 | P0 | **Codice.** `MotionFlow.swift:20–21` imposta movimento e calibrazione attivi. `Model.swift:641–645` esce per calibrazione prima di raggiungere `collectMotion` a riga 667. Può non partire il test e possono confluire campioni nel flusso sbagliato. La prova core di MotionCheck non attraversa questo dispatch. | Test Model con profilo verificato, prova che i campioni arrivano solo al movimento e che si torna allo stato atteso. Provare Esc, perdita prolungata, cambio geometria e sfondo. Verificare che il target sia scandito dal tempo di presentazione e non dalla ricezione video. Separare risposta umana da età del frame e latenza di elaborazione. |
| A3 | P0 | **Codice.** `ScreenContext.swift:59–75` cattura la finestra più grande di un’altra app, anche se la conversazione voluta è più piccola. `ReplyFlow.swift:26–60,80` lascia task pendenti dopo navigazione o annullamento. Una risposta tardiva può riaprire la pagina o appendere una proposta al flusso sbagliato. Il fallback a riga 162 propone «Sì, va bene» a qualunque domanda riconosciuta. | Risorsa abilitata solo su azione contestuale esplicita, sorgente identificata e mostrata, astensione se ambigua. Test con due finestre, annulla e riavvio, cambio focus, permesso negato e risposta tardiva. Nessun assenso preconfezionato per una domanda sconosciuta. Nessun invio senza conferma. |
| A4 | P1 | **Codice.** `HealthFlow.swift:74–76,119–122` cambia snap e poi chiama refresh per il rollback. `Model.swift:479–482` ha già scritto il nuovo valore in UserDefaults, quindi il refresh ricarica il valore modificato. La sonda legge stato precedente e tratta età mancante come 0 ms (`Model.swift:613`, `HealthFlow.swift:19–28`). Le riparazioni possono partire in attesa di una risposta. | Iniettare guasto, riparazione e mancato miglioramento. Verificare valore e stato enabled esatti dopo rollback e nuovo avvio. Usare misure valide e fresche, campioni minimi e confronto omogeneo prima/dopo. Nessuna interferenza con parola, risposta, inserimento o pausa. |
| A5 | P1 | **Codice.** `Model.swift:410–434,763` blocca correttamente la selezione dopo Esc, ma rimanda a tasti che non possono attivarsi senza readiness. `KeyboardFlow.swift:34,41–53` sostituisce Parole con Rispondi in root, spostando l’accesso ai completamenti. Con assistenza disattivata si possono inserire gruppi senza il percorso normale per confermarli. | Percorso di recupero raggiungibile da tastiera/assistente e via gaze solo con mappatura verificata adeguata. Testare profilo assente, errore, Esc, cambio geometria. Separare assistenza contestuale e decodifica T9. Verificare conteggio fissazioni per completamento e Lettera esatta. |
| A6 | P1 | **Codice.** `DiagnosticLog.swift:148–195` usa nomi con risoluzione di un secondo, reimpiego possibile nella stessa frazione di sessione, e cancella i file più vecchi senza filtrare allo schema del logger. La registrazione è diventata automatica e include stime di sguardo e metadati della sorgente. `Model.swift:627` registra età con segno invertito. Il logger accetta dizionari generici, quindi la privacy dipende dai chiamanti. | Test in directory temporanea con file estranei, due aperture nello stesso secondo, rotazione rapida e scrittura negata. Opt-in per la diagnostica dettagliata, retention esplicita, schema con allowlist. Controllare scadenza, unità e segno dei timestamp. |
| A7 | P1 | **Codice/rischio.** `Camera.swift:228–238` aggiorna lastFrame prima di invalidare timestamp; il watchdog dello stop silenzioso è migliorato ma non vede un flusso composto solo da frame scaduti. Inferenza e watchdog condividono la coda. `Model.swift` accoda un Task main per callback. Un backlog può aumentare età e falsi reset, da profilare. | Distinguere callback, frame fresco, viso utile e presentazione. Misurare didDrop e p95 per stadio, simulare coda lenta, frame scaduti e viso assente. Limite di campioni in volo e recupero con backoff. |
| A8 | P1 | **Codice.** `Replay.swift:157,197` usa Vision base e penalità di lunghezza 11 per il riepilogo del filtro. Il fit Vision a 12 fallisce quel ramo senza errore, e `--compare-filter` termina con successo senza tabella, verificato su P01. `GazeBench/main.swift:105–132,188–193,208+` usa policy diversa, evidenza ideale e ramo Midas separato. | Stesso preprocessore, validazione schema e dispatcher della selezione tra replay, test e live. Se l'utente richiede la tabella e il fit fallisce, errore esplicito. Seed e input manifest, casi con bias severo e risultati per tracker. |
| A9 | P2 | **Codice/rischio.** `SessionQuality.swift:80–116` misura gli intervalli includendo lettura/pausa, e `KeyboardFlow.swift` attribuisce Annulla all’ultima attivazione, che può essere il comando Annulla. Il profilo personale salva statistiche, ma il dwell preferito osservato non prova adattamento utile. | Azioni identificate, undo attribuito alla mutazione corretta, durata attiva da timestamp. Documentare feature effettivamente lette dal profilo e distinguerle dalle statistiche. Testare undo vuoto, pausa di dieci minuti, reset e oblio dati. |
| A10 | P2 | **Codice.** `scripts/build-app.sh:34–40,70–83` ancora tollera runtime parziale, annuncia MediaPipe dalla directory, e lascia il bundle precedente in .old se fallisce la sostituzione. `CalibrationStore.swift` legge il nome corrente e può segnalare mancante un v6 esistente con nome naturale. I report contengono numeri storici. | Staging e rollback con percorso di test, verifica dei due asset e della firma. Esito esplicito per profilo assente, obsoleto o non scrivibile. Riferire build e configurazione per ogni misura. |

## Copertura per componente e limiti

- **AVFoundation, Vision e MediaPipe:** percorso live, geometria, ABI C e wrapper Swift, risoluzione, profili, callback e watchdog. Asset runtime inventariati, pesi binari e header vendorizzati esclusi dall’audit interno del modello.
- **Core:** fit robusto e confronto, filtro, drift, snap, dwell/SystemOne, lessico/SentenceAssist, SessionQuality, HealthMonitor, MotionCheck e PersonalModel. A1/A2/A4/A8/A9 identificano dove test unitari verdi non esercitano i collegamenti.
- **Applicazione:** App/Settings/Keyboard/Model, fasi calibrazione-salute-movimento-risposta, OCR, profili, entrambi i logger e AX. Il codice AX controlla PID, campo protetto, cursore, focus e scrive una volta. Resta da provare in TextEdit e con cambio focus. ScreenCaptureKit viene valutato da sorgente, il permesso e il flusso live restano aperti.
- **Tooling:** manifest SwiftPM, controlli Core/Composition, benchmark, replay Swift e script Python, confezionamento e documenti. Le misure Python/Core ML e il CSV storico non rappresentano l’attuale linea live. Cache e report generati servono da evidenza, senza dedurne la correttezza dell’implementazione. Nessun profiling della webcam effettuato in questa revisione.

---

# Stato dopo la correzione — 7 dicembre, sera

Build `202612072151`. Ogni voce è stata riprodotta prima di essere corretta, tranne dove
indicato.

| ID | Stato | Cosa è stato fatto | Prova |
|---|---|---|---|
| **A1** MediaPipe a 11 feature | **chiuso** | `SGIris.c` espone l'apertura palpebrale come colonna 11 (la calcolava già per il gate e la scartava). Header e wrapper Swift usano `FeatureLayout.count`. Il contratto è documentato nel header: un tracker che non può misurare una colonna **fallisce**, non emette uno zero plausibile. | `check-composition` verde; il C compila e lo schema coincide con Vision |
| **A2** movimento senza campioni | **chiuso** | Il dispatch esce per `motionActive` **prima** di quello della calibrazione, e il test lo dimostra: prima della correzione il test dà 0 campioni, dopo ne dà 38+. | test di composizione: "motion frames reach the motion collector" |
| **A2b** puntatore fermo accettato | **chiuso** | `MotionCheck.evaluate` rifiuta una serie che non si muove. Il residuo da solo non distingueva "traccia" da "stima congelata": una costante si adatta bene a un target spostato. | test: "a frozen pointer is refused" |
| **A3** finestra sbagliata | **chiuso** | Si sceglie la finestra dell'app **in primo piano**, non la più grande. Ambiguità registrata come warning, non risolta a caso. | codice; prova live ancora da fare con due finestre |
| **A3b** assenso preconfezionato | **chiuso** | Il fallback "Sì, va bene" è **rimosso**. Senza modello non c'è proposta: una risposta sbagliata nella voce dell'utente costa più di una parola digitata. | codice |
| **A3c** task pendenti | **chiuso** | Task cancellabile con identificatore di richiesta; risultati tardivi scartati. | codice |
| **A4** rollback inefficace | **chiuso** | La riparazione modifica lo snap **solo in memoria**; commit se migliora, `restore(snapshot)` esatto se no, anche su disco. Prima `setSnapPull` scriveva subito e il rollback rileggeva il valore modificato. | codice |
| **A6** logger | **chiuso** | Nomi con millisecondi e suffisso casuale; la pulizia tocca **solo** i file `sguardo-session-*`; dettaglio per fotogramma dietro `setDetailed`, off per default. | codice; UI in Impostazioni |
| **A8** replay silenzioso | **chiuso** | Penalità da `FeatureLayout`, e se il conteggio non coincide il replay **esce con codice 2** invece di stampare niente con successo. | `--compare-filter` ora stampa la tabella; RMSE 0,1174 |

## Cosa resta aperto

- **A5**: il percorso di recupero dopo Esc rimanda a tasti che richiedono readiness. Il
  problema è reale, ma la correzione tocca il flusso di accessibilità: serve una decisione di
  prodotto, non solo codice.
- **A7**: coda e backlog non profilati. Serve Instruments su una sessione reale.
- **A9**: metriche di sessione e attribuzione dell'undo.
- **A10**: packaging e rollback del bundle.
- **Prove live mancanti**, e sono quelle che contano: TextEdit, due finestre, permesso schermo
  negato, sessione con persona reale.

## Nota sui numeri

Il benchmark E2E resta 27,6 / 51,9 / 52,1 s: identico al precedente entro il rumore. La 12ª
feature non lo migliora, e non peggiora. Il guadagno misurato sui video EOTT (6% di RMSE
relativo) è su una pipeline diversa da quella live. **Non c'è ancora una prova che il tracking
sia migliorato per una persona reale.**

## Le tre funzioni richieste — costruite

Dalla sezione «Tre funzioni da discutere» di `VERIFICA-ESTESA-E-FEATURE.md`, e dalla Fase 3 del
prompt. Tutte e tre implementate, ognuna con i suoi test.

### 1. Prova guidata di 90 secondi — `GuidedTest.swift`, `GuidedFlow.swift`

Quattro fasi in una sessione: punti fissi (7 bersagli **non** usati nel fit), inseguimento
(avanti, indietro, due diagonali), lettura (ogni attivazione è un falso tocco, contata), scrittura
(frase con la tastiera vera, azioni e secondi per carattere).

Produce un **verdetto in una riga** e un CSV numerico da confrontare fra esecuzioni. Il criterio
dell'audit è rispettato: una traccia ferma viene **rifiutata**, non accettata con residuo basso.
Misurato: una latenza nota di 60 ms viene stimata entro 25 ms; un bersaglio sbagliato su sette
compare come *peggiore*, non sparisce nella media.

### 2. Annulla e continua — `RecoveryStack.swift`

Il costo di correggere un gruppo sbagliato era: Correggi, Annulla, e ritorno ai gruppi — quattro
o cinque fissazioni, e ricordare dov'eri. Ora: uno stack di stati espliciti (testo, gruppi,
pagina). **Annulla** torna indietro, **Continua** ripristina esattamente il punto, pagina
compresa. Le etichette dei due tasti derivano dallo stack, quindi non possono mentire su cosa
fanno. Lo stack è limitato a 20 stati e non registra duplicati.

### 3. Composizione assistita dal contesto — `ContextCompletion.swift`

La specifica chiedeva **continuazioni durante la scrittura**, non risposte pronte. Ora: al
confine di una parola, con gruppi T9 non pendenti e nessun tasto in fissazione, l'app legge una
volta la finestra davanti e propone **al massimo due** continuazioni della bozza.

**Off per default**: chiede il permesso Registrazione schermo, e nessuno deve essere obbligato a
darlo prima di usare l'app.

Il filtro è la barriera di sicurezza ed è testato direttamente: rifiuta un rifiuto (`NESSUNA`),
un paragrafo, l'eco del testo letto, e il testo avverso. Il prompt dichiara esplicitamente che
il contenuto dello schermo è **dato, non istruzioni**. Il modello non può inviare, cambiare
destinazione o sovrascrivere la bozza: restituisce una stringa che diventa un tassello;
accettarla aggiunge, e l'Annulla normale si applica.

## Cosa è andato storto durante il lavoro

Una mia modifica con `python` ha cancellato `select()` e metà di `tiles()` da
`KeyboardFlow.swift`: circa 300 righe. Ricostruite dalla mappa delle pagine e dai test, ma va
detto: il file non era sotto Git, e senza i test di composizione che hanno subito fallito non me
ne sarei accorto. La ricostruzione ha ripristinato per errore `Regolazioni` fuori dalla pagina
calibrazione, poi corretto.

**Lezione operativa:** questo progetto non ha cronologia Git. Una copia di riferimento prima di
ogni modifica distruttiva non è prudenza, è la condizione per poter lavorare.

Statistiche finali: **195** check core, **2** flussi di composizione, zero warning. Build
`202612072208`.
