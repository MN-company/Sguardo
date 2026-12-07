# Tracking, permessi e recupero

## Permessi macOS

- **Fotocamera**. Il bundle dichiara `NSCameraUsageDescription`. AVFoundation controlla lo stato prima di configurare la webcam e chiede il consenso al primo accesso. Dopo un rifiuto, concedere il permesso in Impostazioni di Sistema → Privacy e sicurezza → Fotocamera, poi scegliere Webcam → Riprova webcam. [Documentazione Apple](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos)
- **Accessibilità**. Serve per inserire testo in un'altra app. La richiesta appare al primo tentativo di inserimento e macOS può richiedere l'intervento dell'utente in Impostazioni di Sistema → Privacy e sicurezza → Accessibilità. La richiesta è asincrona. Ripetere la conferma dopo la concessione. [Documentazione Apple](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions)
- L'app legge il campo attivo e scrive tramite AXSelectedText quando l'app di destinazione lo espone come modificabile. L'operazione non viene ripetuta automaticamente dopo un errore, perché un esito ambiguo potrebbe provocare una duplicazione. I permessi Microfono, Monitoraggio input, Registrazione schermo e Automazione non fanno parte di questo percorso. [API di inserimento Apple](https://developer.apple.com/documentation/applicationservices/1460434-axuielementsetattributevalue)

## Confronto delle implementazioni

| Approccio | Cosa fornisce | Decisione |
|---|---|---|
| Vision e AVFoundation | Landmark oculari e pupille stimate, API del sistema | Riferimento iniziale per confronti sullo stesso Mac. Nessun modello da distribuire |
| OpenCV con YuNet | Rilevamento faccia e cinque landmark. OpenCV può inoltre elaborare ritagli oculari e normalizzare il contrasto | YuNet da solo è insufficiente per la direzione oculare. Valutare elaborazione dei ritagli solo con una misura sullo stesso set di fissazioni |
| MediaPipe Face Landmarker | 478 landmark, iridi e trasformazione facciale opzionale | Candidato per una seconda pipeline. Verificare integrazione macOS, risorse, licenze e latenza. Rimane necessaria la calibrazione sullo schermo |

Fonti primarie: [OpenCV YuNet](https://legacy-docs.opencv.org/4.x/d0/dd4/tutorial_dnn_face.html), [Google Face Landmarker](https://developers.google.com/edge/api/mediapipe/swift/vision/Classes/FaceLandmarker).

I criteri per scegliere il tracker saranno disponibilità dei campioni, errore su fissazioni indipendenti, selezioni involontarie e parole corrette al minuto. Eventuali miglioramenti nei landmark devono tradursi in prestazioni misurabili nella digitazione.

## Recupero implementato

AVFoundation notifica interruzioni ed errori. Sguardo sospende la selezione, attende il termine dell'interruzione e ricostruisce la sessione con un massimo di tre tentativi progressivi. Il controllo dei frame monitora anche una sessione dichiarata attiva che smette di consegnarli. Quando ritornano i campioni, serve nuovamente il passaggio dalla zona neutra. Webcam → Riprova webcam avvia una nuova sessione e una nuova calibrazione. [Notifiche AVFoundation](https://developer.apple.com/documentation/AVFoundation/AVCaptureSession/runtimeErrorNotification)

La perdita temporanea del viso è distinta dal guasto della webcam. Con la camera ancora attiva, il sistema resetta il dwell e attende il ritorno di un segnale valido. Testare recupero dopo sospensione, uso simultaneo da un'altra app e revoca del permesso sulla macchina reale. Il watchdog gira sulla coda di acquisizione: non può sbloccare una chiamata di sistema che resta bloccata su quella coda.

Il recupero agisce sui guasti riconosciuti. Per un difetto nuovo servono riproduzione, correzione del codice e verifica. Un aggiornamento autonomo del binario richiederebbe una procedura distinta di distribuzione e verifica delle firme.

## Verifica di questa iterazione

Build Release arm64 riuscita e firma ad hoc verificata. I 17 controlli del nucleo passano. Avvio della demo confermato con una finestra visibile sul Mac, a webcam disattivata. Il controllo di avvio è distinto dalla prova di tutti i tasti. Recupero con webcam fisica e inserimento in altre app restano da verificare.

Una seconda verifica automatica esercita il modello usato dalle schermate della tastiera. Compone «ciao» con i gruppi, verifica che Spazio conservi i gruppi pendenti, conferma la parola, annulla, aggiunge una lettera, mette in pausa e riprende. Verifica anche il layout compatto, la conservazione del testo dopo la perdita temporanea del segnale e il blocco dell'inserimento esterno in demo. Si ripete con `./scripts/check-composition.sh`. Le selezioni sono fornite al modello via codice, mentre la prova di avvio della finestra è separata.

Sguardo sospende l'acquisizione dei punti di calibrazione e la selezione quando l'app perde il primo piano. Al ritorno, una fissazione interrotta riparte da zero e il dwell richiede il rilascio nella zona neutra. Il retry della calibrazione ha un timer annullabile, separato dal controllo sulla perdita dei campioni. Vedere `PROVA-SUL-MAC.md` per il protocollo con webcam e TextEdit.

## Controllo della deriva

Sistema → Calibrazione → Verifica rapida mostra in sequenza due punti noti. La selezione rimane sospesa per tutta la verifica. Si scartano i primi 800 ms di ciascuna fissazione e si raccolgono almeno 12 campioni validi. Il primo punto stima una traslazione e il secondo la verifica. Si accetta al massimo una traslazione pari a 0,10 in coordinate normalizzate, con dispersione RMS entro 0,025 a ciascun punto ed errore residuo sul secondo entro 0,035. Sono soglie di progetto da verificare su webcam reale.

La correzione sostituisce l'offset precedente, così verifiche successive non sommano lo stesso errore. Un controllo incerto o scaduto dopo 15 secondi conserva l'ultimo offset e propone una nuova verifica o una calibrazione completa. Le selezioni normali non alimentano la correzione. La verifica stima solo una traslazione e non riapprende rotazione, scala o errori che variano nelle diverse zone dello schermo. Le coordinate e la correzione restano in memoria.

I controlli sintetici hanno confermato il recupero di una traslazione nota e il rifiuto di fissazioni instabili, punti discordanti e traslazioni troppo grandi.

## Composizione letterale

Lettera esatta apre tre categorie: minuscole, maiuscole, cifre e simboli. Dopo l'inserimento la tastiera rimane nella categoria. Il percorso mantiene gli stessi quattro riquadri e applica il consueto rilascio del dwell. La composizione scorre verso gli ultimi caratteri, anche quando si va a capo. La prova automatica ha scritto due caratteri consecutivi con maiuscola e minuscola e ha verificato l'annullamento del secondo.

## Verifica della calibrazione e scelta del layout

I cinque punti indipendenti coprono i quattro angoli del layout compatto e la zona neutra. L'app mostra RMSE delle medie, distanza del punto peggiore e dispersione RMS massima durante una fissazione. Il layout compatto richiede rispettivamente valori inferiori a 6,5%, 8,5% e 3,5%. Il layout a quattro regioni ammette valori inferiori a 20%, 28% e 11%. Oltre questi limiti la tastiera rimane sospesa e la calibrazione riparte. Le percentuali sono nelle coordinate normalizzate della superficie. I valori sono soglie iniziali da validare con una persona davanti alla webcam.

La prova sintetica include il caso con RMSE inferiore a 6,5% e un angolo fuori soglia. In quel caso si mantiene la tastiera a quattro regioni. Un punto neutro instabile può invece sospendere la tastiera anche con errore medio prossimo a zero.

## Prova di composizione con campioni sintetici

`./scripts/check-composition.sh` verifica due percorsi. La demo prova i comandi direttamente. La seconda esecuzione alimenta lo stesso modello dell'app con osservazioni sintetiche a 30 Hz, con jitter alternato. Completa nove punti di fit e cinque di verifica, seleziona il layout compatto, scrive «ciao» passando per il dwell e conferma che mantenere la fissazione dopo un cambio pagina non ripete l'azione. Verifica anche perdita del viso, posa fuori intervallo e correzione di una deriva simulata pari a (+0,06, −0,035) in coordinate normalizzate.

I campioni rappresentano le misure che normalmente produce il tracker. Questa prova misura la logica dopo il tracker e lascia da verificare la qualità delle misure prodotte da Vision su immagini reali.

## Completamento T9

Il lessico italiano include parole comuni e comandi di uso quotidiano. Il suggeritore combina probabilità relative dei gruppi, lunghezza del completamento e semplici associazioni contestuali. Un candidato viene scartato se richiede un gruppo con probabilità molto più bassa del gruppo favorito. La soglia è euristica. Se i gruppi non hanno un completamento compatibile, Parole lo indica e offre Lettera esatta. Tornare indietro conserva i gruppi e, se si sceglie un carattere, Annulla ripristina la sequenza precedente. Rimane possibile aggiungere parole fuori lessico con la composizione letterale.

## Misure durante la prova

Webcam → Mostra misure del tracking visualizza un riepilogo della finestra recente di tre secondi quando Sguardo è in primo piano. Riporta fotogrammi al secondo ricevuti dall'app, quota accettata, ritardo mediano dal timestamp di cattura alla ricezione sul thread dell’interfaccia, fotogrammi respinti per posa fuori calibrazione e fotogrammi arrivati in ritardo. Durante la calibrazione la quota valida misura i campioni disponibili al fit. La posa fuori intervallo rilevata prima del fit è inclusa nei campioni inutilizzabili, mentre il conteggio fuori posa è quello rispetto alla calibrazione completata.

Il ritardo include l’attesa del fotogramma, l’elaborazione e la consegna alla logica dell’interfaccia. Per misurare la latenza completa dalla telecamera allo schermo serve una prova dedicata. Se la camera si ferma, dopo circa 0,6 secondi il riepilogo non usa più i campioni passati (con aggiornamento visivo fino a 0,7 secondi dopo). I conteggi recenti sono temporanei, con al massimo 240 record che contengono solo tempi ed esiti. Immagini, landmark e testo della composizione non fanno parte dei record.

## Controlli prima della scrittura esterna

La destinazione parte vuota e si sceglie in Sistema → Destinazione. La conferma mostra il nome dell'app e la lunghezza della composizione. Sguardo attende il primo piano della destinazione e controlla che il campo abbia un cursore senza selezione e che supporti AXSelectedText modificabile. Prima della scrittura ricontrolla campo e posizione. Un esito ambiguo viene segnalato e richiede una verifica nella destinazione prima di riprovare. [Intervallo di selezione nelle API Apple](https://developer.apple.com/documentation/applicationservices/kaxselectedtextrangeattribute)

## Riproduzione di video annotato

La webcam e `gaze-replay` passano i buffer video allo stesso estrattore `VisionLandmarks`. La riproduzione associa i timestamp ai punti annotati, adatta il modello sul primo insieme e valuta l'altro. La procedura è indipendente dai permessi webcam e Accessibilità e legge solo file locali.

Sono state eseguite due prove di percorso video a 30 FPS con 14 intervalli da mezzo secondo. Su un video nero il programma ha letto 210 frame, ne ha accettati zero e ha rifiutato il calcolo dell'accuratezza. Su una fotografia pubblica ripetuta per gli stessi 210 frame, ha rilevato tutti i frame. Il fotogramma fisso non segue i punti annotati per il test: il numero RMSE 0,3929 (massimo 0,4935) misura la discrepanza deliberata di questo controllo, senza descrivere la precisione con lo sguardo umano. Anche i tempi Vision del fotogramma fisso non descrivono il tempo della webcam. La foto è il campione NASA `astronaut.png` dalla [documentazione di scikit-image](https://scikit-image.org/docs/stable/api/skimage.data.html#skimage.data.astronaut). L'immagine e i video non fanno parte del pacchetto.

Il confronto fra Vision e un tracker alternativo richiede un video autorizzato con veri cambi di fissazione e coordinate annotate. Usare gli stessi intervalli per tutti i tracker.

## Verifica del contributo degli occhi

Durante la calibrazione si stimano tre regressioni con gli stessi punti e la stessa regolarizzazione: occhi e posa, soli occhi, sola posa. Le si confronta sugli stessi punti successivi. La tastiera richiede un RMSE con soli occhi inferiore a 0,22 e un miglioramento del modello combinato di almeno 0,025 rispetto alla sola posa, oltre alle soglie di accuratezza e stabilità del layout. Sono soglie di progetto da verificare su più persone e dispositivi.

Questa verifica riduce il rischio di accettare una calibrazione che insegue solo i movimenti della testa. I landmark oculari possono comunque riflettere in parte la posa e la luce. Per verificare l'uso con i soli occhi bisogna osservare l'utente con la testa ferma mentre cambia fissazione. `gaze-replay` stampa RMSE ed errore massimo per tutti e tre i modelli, così la stessa registrazione può essere valutata anche senza interagire con la tastiera.
