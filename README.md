# Sguardo — prototipo macOS Apple Silicon

Prototipo Swift/SwiftUI per scrittura tramite sguardo e sola webcam integrata. Elaborazione Apple Vision locale, senza servizi remoti, librerie esterne o pesi da scaricare. Non è ancora una tecnologia assistiva validata per uso quotidiano.

## Build e avvio

Richiede Apple Silicon, macOS 14+, Swift 6 / Command Line Tools recenti. Da questa cartella:

```sh
./scripts/check.sh
./scripts/check-composition.sh
./scripts/build-app.sh          # installa in ~/Applications/Sguardo.app
open ~/Applications/Sguardo.app
swift run -c release gaze-bench --all
```

Il progetto sta in `~/Developer/Sguardo`, fuori da iCloud: la sincronizzazione dei file
può sospendere la lettura dei sorgenti e confondere il bundler. La build finale viene
sempre installata in `~/Applications/Sguardo.app`, un percorso fisso: macOS lega i permessi
di Fotocamera e Accessibilità al percorso del bundle, quindi ricostruire non deve spostare
l'app. Il progetto è apribile da `Package.swift` in Xcode. Avviare il bundle `.app`, non
`swift run Sguardo`: il bundle contiene la descrizione per il permesso webcam. Non serve
connessione durante l'esecuzione.

### Autorizzazioni

Aprire **Sguardo → Impostazioni…** (`Cmd + ,`): la finestra è usabile con mouse e tastiera
(Tab, Spazio, frecce) e mostra lo stato di Fotocamera e Accessibilità, con i pulsanti per
aprire i pannelli di sistema.

Se il promemoria di sistema non appare — succede alle build firmate con un certificato
Apple Development ma non notarizzate — macOS non aggiunge l'app al pannello da sola. In
**Impostazioni di Sistema → Privacy e sicurezza → Accessibilità** premere `+` e scegliere
`~/Applications/Sguardo.app`. Il permesso sopravvive alle ricostruzioni finché il percorso
del bundle resta questo.

## Primo utilizzo

[Guida a uso, test e fine-tuning manuale](reports/PROVA-SUL-MAC.md).

1. Aprire l'app. Il permesso webcam di macOS richiede una conferma di sistema: può servire un assistente. Il permesso Accessibilità viene richiesto alla conferma del primo inserimento esterno oppure da Webcam → Controlla permessi. I dialoghi di sistema, il lancio e l’eventuale installazione possono richiedere mouse o assistenza.
2. Sedersi di fronte alla webcam integrata, con luce uniforme, senza cambiare la posizione del display. Guardare ogni punto: 9 punti di calibrazione e 5 punti differenti di verifica. Ogni punto richiede almeno 2,2 secondi e 12 campioni validi dopo l'assestamento. Con un viso non valido la raccolta del punto ricomincia.
3. La scrittura si attiva dopo la verifica di errore medio, punto peggiore e oscillazione durante la fissazione. Almeno il 60% dei campioni di ogni punto deve inoltre indicare il tasto corrispondente con la confidenza richiesta dalla tastiera (o ricadere nella zona neutra per il punto di rilascio). Se una sola zona scende sotto la soglia, Sguardo ripete quel punto una volta e rivaluta tutti i risultati. Se la verifica fallisce ancora, ricomincia la calibrazione. Se il segnale è abbastanza preciso, cinque fissazioni aggiuntive verificano le celle interne della griglia compatta. Se un tasto piccolo risulta inaffidabile o la verifica aggiuntiva supera 25 secondi, Sguardo mantiene il layout grande. Le soglie sono provvisorie e vanno provate con la webcam.
4. Guardare un riquadro fino al completamento della barra. Dopo ogni scelta **non serve tornare in alto**: basta spostare lo sguardo di poco, verso il tasto successivo (circa il 5% dello schermo), e la selezione successiva è armata. Restare fermi sullo stesso riquadro non ripete l'azione. La zona neutra in alto resta una via di rilascio, ma è facoltativa. Con la modalità meno stanchezza i fissaggi sono più corti.
5. Con verifica sufficiente per il layout compatto, Scrivi mostra otto gruppi e una cella Altro/indietro. Dopo il primo gruppo puoi continuare sulla stessa griglia oppure scegliere Parole dalla nona cella. Altrimenti Scrivi → coppia di gruppi → gruppo: aggiunge un segnale T9. Parole mostra fino a due candidati, confermati soltanto con una scelta esplicita. Per parole fuori vocabolario: Scrivi → qualsiasi coppia → Lettera esatta, poi scegli Minuscole, Maiuscole o Cifre e simboli. Dopo ogni carattere, Sguardo rimane nella categoria. Indietro risale di un livello e Fine torna alla tastiera principale. Parole riserva sempre un tasto a Lettera esatta. Si può tornare alla parola in corso senza perdere i gruppi, oppure scegliere un carattere e usare Annulla per recuperare la sequenza precedente. Nel layout compatto, Altro/indietro apre la pagina da cui scegliere Lettera esatta o Menu.
6. Correggi offre annullamento locale, cancellazione e spazio. Sistema offre pausa, calibrazione e destinazione. In Calibrazione → Verifica rapida puoi controllare la deriva guardando due punti. Una correzione di posizione viene applicata soltanto se i due risultati concordano. Ricalibra ripete la procedura completa. In pausa la webcam rimane attiva per consentire la ripresa con lo sguardo.
7. Per scrivere in un'altra app: predisporre un normale campo di testo nell'app, poi Sistema → Destinazione → Scegli app. Inserisci → spostare lo sguardo su un altro tasto (o tornare in alto) → Conferma inserimento. Abilitare Sguardo in Impostazioni di Sistema → Privacy e sicurezza → Accessibilità, se richiesto. Solo le app che espongono `AXSelectedText` modificabile sono supportate. Non vengono simulati tasti, non viene usata la clipboard e non viene premuto Invio. Lasciare un cursore senza selezione nella destinazione. Sguardo blocca la scrittura se rileva testo selezionato o un cambio di campo.

La composizione resta visibile dopo l'inserimento: un secondo invio esplicito può duplicarla. L'annullamento interno non annulla scritture già accettate da altre app. Il prototipo rifiuta i campi con subrole AXSecureTextField; non usarlo per credenziali o dati sensibili. Non tutte le app espongono semanticamente il tipo di campo.

## Architettura e privacy

- `Sources/GazeCore`: regressione robusta con ridge scelto per GCV, uno snap magnetico a isteresi, filtro adattivo anti-tremore, probabilità gaussiane dei riquadri, dwell con rilascio per spostamento, lessico locale, associazioni semantiche e contesto bigramma per l'aiuto alla frase.
- `Sources/Sguardo`: webcam AVFoundation; occhi e pupille stimati da Vision; posa, traslazione e scala del viso come regressori; calibrazione temporizzata; UI a quattro regioni; inserimento tramite Accessibilità.
- `docs/experiments/`: registro degli interventi con SHA, comandi, metriche e motivazione. `EXP-001` documenta la posa Vision: la richiesta a soli landmark non stima yaw/pitch/roll (l'header Vision li attribuisce a `VNDetectFaceRectanglesRequest`); le tre colonne erano placeholder a zero. Ora l'osservazione distingue "non misurata" da "zero", il fit registra cosa ha visto, e un frame in disaccordo col modello è rifiutato con motivo. La posa reale a due stadi è opt-in (`sguardo.vision.poseFromRectangles`, default off) finché non misurata su persona.
- `Sources/GazeBench`: simulazioni ripetibili con seme fisso di bias, jitter e drift. Non riproducono immagini né inferenza Vision.
- `Checks` e `scripts/check.sh`: controlli automatici eseguibili anche con i soli Command Line Tools. `Tests`: suite XCTest aggiuntiva eseguibile con `swift test` quando è disponibile Xcode completo; nessun test hardware implicito.

La build standard elabora la webcam con Vision. MediaPipe è opzionale e usa un modello locale. I fotogrammi e il testo composto restano in memoria durante la sessione. Le calibrazioni verificate di Vision e MediaPipe vengono salvate in profili separati in `~/Library/Application Support/Sguardo` e ricontrollate all’avvio del tracker corrispondente. La finestra Impostazioni (`Cmd + ,`, usabile con mouse e tastiera) sceglie il tracker, lo snap magnetico e la sua forza, la modalità meno stanchezza, i tasti grandi, l'aiuto alla frase, il riconoscimento di più visi e mostra lo stato dei permessi. Il menu Webcam consente di cancellare il profilo attivo. La diagnostica su disco è facoltativa e salva misure e coordinate stimate. Video e testo composto sono esclusi dal log.

## Stato delle prestazioni

Vedere `reports/REPORT.md` e i risultati allegati. Compilazione e simulazioni possono essere verificate senza accendere la webcam. Precisione, latenza reale, parole/minuto, affaticamento e inserimento in altre app richiedono una sessione reale e non sono dichiarati verificati.

## Demo senza webcam

Apri con `open -n ~/Applications/Sguardo.app --args --demo`. Usa il mouse oppure i tasti da 1 a 4 nell'ordine dei riquadri (da sinistra a destra, dall'alto in basso). La demo usa le stesse schermate di composizione, selezione letterale, correzione e pausa. La webcam resta spenta e l'inserimento in altre app è disabilitato. Per la prova con lo sguardo, chiudi la demo e riapri normalmente.

I permessi, il confronto tra Vision e le alternative e il recupero della webcam sono descritti in `reports/IMPLEMENTAZIONE.md`.

## Confrontare il tracker su un video locale

```sh
swift run -c release gaze-replay /percorso/video.mov /percorso/fissazioni.json
```

Usare come schema `reports/replay-example.json` e sostituire i tempi con quelli del video. Indicare intervalli di fissazione stabile, evitando i passaggi tra punti. I tempi partono dal primo fotogramma e le coordinate sono normalizzate nella superficie osservata, con origine in alto a sinistra. Servono almeno nove punti distinti per la calibrazione e cinque per la verifica, in sequenza temporale e senza sovrapposizioni. Usare punti di verifica diversi da quelli di fit per misurare la capacità di generalizzare a nuove posizioni. Il campo `orientation` descrive l'orientamento EXIF del fotogramma decodificato (1 per un fotogramma già diritto). Con video ruotati controllare questo valore.

Il programma legge soltanto file locali e usa lo stesso estrattore Vision della webcam. Stampa disponibilità per intervallo, tempo di elaborazione Vision e distanza dai punti di verifica. Con meno di 12 campioni validi in qualunque intervallo interrompe il fit e segnala che manca una misura affidabile. I risultati riguardano il video e le etichette inserite.

### Regolazioni con lo sguardo

Sistema → Calibrazione → Regolazioni permette di aggiungere 0,45 secondi al tempo di fissazione o tornare al tempo standard. La durata continua ad adattarsi all’incertezza del segnale. Da qui puoi anche scegliere **Sempre quattro regioni** per mantenere i tasti grandi. Le preferenze valgono per la sessione corrente e si applicano anche dopo una ricalibrazione. Con il layout grande, **Scrivi** mostra quattro coppie di gruppi. Apri una coppia per scegliere un gruppo o passare a **Parole**, **Lettera esatta** o **Menu**. Dopo ogni gruppo torni alle quattro coppie.

Il confronto sperimentale con il rilevamento dell’iride di MediaPipe è in `scripts/bench/iris_replay.py`. È uno strumento indipendente dall’app, con ambiente Python facoltativo e video locali. Le versioni e i risultati del confronto sono nel report `reports/CONFRONTO-TRACKER.md`.

### Replay nativo MediaPipe (sperimentale)

Il replay Swift può usare MediaPipe 1.3.0 via API C su Apple Silicon. In una cartella locale fidata, predisporre `libmediapipe.dylib` dal pacchetto ufficiale arm64 e `face_landmarker.task` float16/1. Il runtime non è incluso nell'app. I sorgenti C upstream sono fissati a v1.3.0 con licenza Apache-2.0 in `Sources/CMediaPipe/vendor/LICENSE`.

```sh
swift run -c release gaze-replay video.mp4 fissazioni.json --iris-runtime /percorso/runtime --compare-ridge
```

Usare video diritto. Il replay MediaPipe elabora anche i frame fra gli intervalli annotati per preservare la continuità del modello video. La webcam usa Vision all’avvio normale. Per provare MediaPipe dal vivo con lo stesso runtime:

```sh
open -n ~/Applications/Sguardo.app --args --iris-runtime /percorso/assoluto/runtime
```

Chiudere prima l’altra istanza per liberare la webcam. MediaPipe rifà la calibrazione a ogni avvio e non usa né riscrive quella salvata da Vision. In caso di errore il tracker resta fermo. Riprova webcam ricarica lo stesso tracker, oppure si può riaprire normalmente per usare Vision.

Sul replay EOTT P_01 la variante nativa ha elaborato il filmato con mediana 27,5 ms e p95 54,5 ms. Modello combinato corrente: RMSE 0,2326, massimo 0,3204. Segnale insufficiente per sbloccare la tastiera secondo le soglie attuali. Dettagli in `reports/p01-mediapipe-native.txt`. Misura offline, senza camera attiva.

Con il runtime già in `runtime/mediapipe`, puoi anche scegliere **Webcam → Usa MediaPipe al prossimo avvio** e riaprire Sguardo. Il menu mostra il tracker attuale. Se i file del runtime vengono rimossi, un avvio normale torna a Vision. L’argomento esplicito `--iris-runtime` ha precedenza sul menu.

All’avvio con una calibrazione Vision salvata, Sguardo verifica due punti prima di abilitare la tastiera. Se la verifica fallisce o scade, parte la calibrazione completa.

La diagnostica a schermo non salva log. Per registrare un problema, attiva **Webcam → Salva diagnostica in questa sessione**. Ogni registrazione crea un file locale fino a 2 MB in `~/Library/Logs/Sguardo`, con tempi, coordinate stimate e indicatori di calibrazione. Non include video o testo composto. Disattivare il menu interrompe la scrittura. I file precedenti restano disponibili.

`swift run -c release gaze-bench --e2e` genera [il benchmark sintetico di selezione](reports/benchmark-e2e.csv). Ogni parola conta solo se tutte le selezioni previste riescono. Il test interrompe la frase al primo errore o timeout. Usa le soglie probabilistiche della tastiera, con incertezza e durata della fissazione fissate per scenario e gruppi T9 sintetici. Il flusso reale dell'app è verificato separatamente da `scripts/check-composition.sh`.

### Laboratorio comparativo EXP-003 (locale, facoltativo)

Il branch di sviluppo contiene un registratore sperimentale separato, replay paired, regressione QR e confronto di calibrazione 9/13/25/50 punti, oltre al backend neurale offline Saccade.js. Non sono nuovi default di produzione. Leggere [EXP-003](docs/experiments/EXP-003-research.md) prima di acquisire dati. I video e le feature personali non devono essere committati o caricati.
