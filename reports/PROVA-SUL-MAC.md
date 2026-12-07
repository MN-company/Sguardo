# Prima prova di Sguardo sul Mac

Usare la webcam integrata, con luce frontale e il Mac nella posizione abituale. Per l'inserimento preparare un documento vuoto in TextEdit e lasciare il cursore nel documento. Il test iniziale può richiedere mouse o assistenza per i permessi di macOS. Usare testo di prova senza dati personali. Attivare Webcam → Mostra misure del tracking e annotare FPS, percentuale di campioni validi, tempi di elaborazione e conteggi fuori posa o in ritardo.

| Prova | Azione | Evidenza da annotare |
|---|---|---|
| Calibrazione | Guardare i nove punti e poi i cinque punti di verifica. Se richiesto, completare i cinque punti aggiuntivi per i tasti piccoli | Durata, RMSE, esito, layout scelto. Se il controllo fallisce, annotare la zona indicata e la percentuale riconosciuta |
| Selezione intenzionale | Aprire Scrivi due volte tornando nella zona neutra dopo ciascuna scelta | Le due aperture sono deliberate e una fissazione continua non attiva la schermata successiva |
| Lettura senza selezione | Leggere la composizione nella zona neutra per 30 secondi | Numero di selezioni involontarie |
| Composizione | Scrivere «ciao come» con i gruppi e aggiungere un carattere letterale, poi risalire con Indietro e scegliere Fine | Tempo dal primo comando alla frase completa, errori, correzioni, testo finale |
| Correzione | Annullare la lettera letterale e confermare la frase | La parola resta e l'ultima lettera scompare |
| Interruzione | Distogliere il viso, poi tornare senza guardare subito la zona neutra | Il testo resta. La selezione riprende dopo il rilascio |
| Ripresa | Riportare Sguardo in primo piano e tornare alla zona neutra | Nessuna selezione accumulata mentre l'app era in secondo piano |
| Testo esterno | Scegliere TextEdit come destinazione e confermare l'inserimento | Il documento contiene la frase una sola volta. Annotare il messaggio se l'app rifiuta l'operazione |
| Deriva | Ripetere la composizione dopo 10 minuti nella stessa posizione | Confrontare errori e tempi. Se la mira si è spostata, provare Calibrazione → Verifica rapida e ripetere la frase. Annotare l’esito e l’eventuale necessità di una calibrazione completa |

Annotare risultati e ambiente. Tenere separati i tentativi con mouse o tastiera, le sessioni con solo sguardo e le eventuali modifiche a luce o posizione. Per confrontare due tracker usare stessa geometria, frase e procedura, alternando l'ordine tra le sessioni.

## Uso quotidiano

1. Apri **Sguardo.app** normalmente. Se macOS lo chiede, consenti **Fotocamera**. Per scrivere in TextEdit serve anche **Impostazioni di Sistema → Privacy e sicurezza → Accessibilità → Sguardo**. Il primo passaggio può richiedere mouse o assistenza.
2. Guarda ogni punto fino al cambio automatico. Poi fissa **Scrivi**, scegli il gruppo e torna nella fascia superiore fra le scelte. Nel layout grande seleziona prima la coppia, poi il gruppo. Per `ciao` usa `ABC → GHI → ABC → MNO`. In **Parole**, fissa il suggerimento per confermarlo. Usa **Lettera esatta** per comporre un nome o un termine fuori dizionario.
3. Per inserire il testo, lascia il cursore in un documento vuoto di TextEdit senza selezionare testo. In Sguardo scegli **Sistema → Destinazione → Scegli app → TextEdit → Inserisci → Conferma inserimento**. Verifica che il testo compaia una sola volta.
4. Per esplorare i comandi senza attivare la webcam, chiudi Sguardo e avvia la demo con il comando qui sotto. Usa clic o tasti numerici. L’inserimento esterno è disabilitato in demo.

```sh
open -n "/Users/mnbrain/Applications/Sguardo.app" --args --demo
```

## Regolazione senza codice

- **Il puntatore oscilla con la testa ferma.** Prova **Sistema → Calibrazione → Regolazioni → Sempre quattro regioni**. Se restano attivazioni involontarie, prova in una sessione successiva **Fissazione più lunga** (+0,45 s). Confronta il numero di errori e il tempo di composizione.
- **Il puntatore rimane spostato nella stessa direzione.** Prova **Calibrazione → Verifica rapida**. Verifica poi un tasto su ogni lato. Se lo spostamento varia tra centro e bordi, oppure hai cambiato posizione o inclinazione del display, ripeti la calibrazione completa.
- **Il puntatore sparisce o resta in ritardo.** Apri **Webcam → Mostra misure del tracking**. Annota FPS, campioni validi, ritardo mediano e p95 in ms, conteggio fuori posa e conteggio in ritardo. Il p95 indica la soglia entro cui rientra circa il 95% delle misure recenti. Se sale mentre la mediana resta bassa, ci sono ritardi intermittenti. Una percentuale bassa di campioni validi può dipendere da luce, posa o tracker. Prova una sola modifica per volta. Se la camera si ferma, usa **Webcam → Riprova webcam**.
- **Vuoi confrontare Vision e MediaPipe.** Se il menu offre **Usa MediaPipe al prossimo avvio**, alterna i due tracker riavviando l’app. Fai una calibrazione con ciascuno, usa la stessa luce e posizione, e ripeti la stessa frase. Il modello MediaPipe è facoltativo e locale. Ogni tracker ha un profilo separato e lo controlla su due punti dopo il riavvio. Per un confronto partendo da zero usa Cancella calibrazione del tracker attuale.

Per ogni variante fai tre tentativi della frase `ciao come` e 30 secondi di sola lettura. Registra il tempo mediano, il numero di selezioni errate, i tentativi scaduti e le attivazioni durante la lettura. Usa la variante che riduce gli errori senza rendere la scrittura troppo lenta per te. Per raccogliere un problema specifico usa **Webcam → Salva diagnostica in questa sessione**, poi **Apri ultimo log di questa sessione**. Il log resta sul Mac e contiene coordinate stimate e indicatori di calibrazione. Registra anche tracker, frequenza del filtro, layout e durata di fissazione selezionata. Video e testo digitato sono esclusi.

## Fine-tuning manuale nel codice

La calibrazione riaddestra localmente la regressione che traduce occhi e posa in coordinate. Le modifiche sotto regolano quella regressione, il filtro e la selezione. I modelli preaddestrati Vision e MediaPipe mantengono i propri pesi.

Crea una copia di prova con un’identità distinta. Usa Vision in questa copia e ricalibra ad ogni avvio. macOS può chiedere autorizzazioni separate.

```sh
cd "/Users/mnbrain/Developer/Sguardo"
prova="$(mktemp -d "${TMPDIR:-/tmp}/sguardo-tuning.XXXXXX")"
rsync -a --exclude .build --exclude dist --exclude runtime ./ "$prova/"
cd "$prova"
sed -i '' 's/local.sguardo.prototype/local.sguardo.tuning/g' scripts/build-app.sh
```

| Sintomo | Parametro da provare | Confronto |
|---|---|---|
| Piccole oscillazioni continue, puntatore ancora reattivo | In `Sources/GazeCore/Core.swift`, modifica `AdaptiveFilter.defaultCutoff` e prova la frequenza base `0.55 → 0.45`. | Tieni fermo lo sguardo e poi cambia tasto. Misura sia l’oscillazione sia il tempo per agganciare il nuovo tasto. |
| La mira segue troppo i piccoli movimenti della testa | Nello stesso file, in `Calibration.defaultPenalties`, prova `poseRidge: 0.05 → 0.075`. | Rifai l’intera calibrazione. Confronta errore e tasti raggiungibili. Un valore maggiore riduce il peso dei regressori di posa e può peggiorare la compensazione utile. |
| La mira è buona ma partono clic involontari | Usa prima **Fissazione più lunga**. Nel codice, `Sources/GazeCore/InteractionPreferences.swift` contiene l’aggiunta `0.45`. | Misura le attivazioni durante la lettura e il tempo della stessa frase. |

I valori sono tentativi iniziali. Cambia un solo parametro, annota vecchio e nuovo valore e ricalibra dopo ogni modifica al filtro o alla regressione. Tieni i punti di verifica esclusi dall’addestramento. Confronta la nuova build anche su una frase che non hai usato per scegliere i parametri. Se la variante peggiora, ripristina il valore precedente nella copia.

```sh
./scripts/check.sh && ./scripts/check-composition.sh && ./scripts/build-app.sh
swift run -c release gaze-bench --e2e
open -n ~/Applications/Sguardo.app
```

Il benchmark sintetico esercita filtro e selezione su perturbazioni controllate. Per misurare un cambiamento della regressione usa una nuova calibrazione con webcam o un replay con fissazioni di fit e verifica distinte. Gli esempi e i comandi per il replay sono nel README.

Per confrontare la penalità della posa su una sola registrazione, usa:

```sh
swift run -c release gaze-replay /percorso/video.mov /percorso/fissazioni.json --compare-pose-ridge
```

La tabella confronta quattro valori includendo quello di serie (`0.05`). Leggi insieme errore medio, errore massimo ed esito del controllo sul contributo degli occhi. Scegli una variante da verificare su una seconda registrazione. Il comando produce soltanto misure e non salva una calibrazione.

Il replay mostra anche `Worst fixation RMS spread`, la dispersione peggiore attorno al centro della fissazione prima e dopo il filtro Swift. Se cambi il filtro, confronta questa misura sulla stessa registrazione. Per controllare la reattività, prova anche il passaggio tra tasti nell’app. La sola dispersione durante una fissazione non misura la rapidità del passaggio.

Aggiungi `--compare-filter` al comando di replay per provare quattro frequenze base senza ricompilare tra una variante e l’altra. La colonna `synthetic_transition_ms` misura un passaggio simulato con rumore a 30 FPS. Le colonne di dispersione provengono dal video. Usa la combinazione per scegliere una variante da provare dal vivo.

Se il problema principale è il ritardo nel cambio di tasto, prova `0.75` nella copia di tuning. Nei replay ha cambiato poco l’oscillazione e ha guadagnato un fotogramma nel passaggio simulato. Misura i cambi di tasto e le attivazioni involontarie prima di adottarlo. [Confronto delle tarature](CONFRONTO-TRACKER.md#regolazione-della-reattività-del-filtro)

### Provare il filtro senza ricompilare

Chiudi Sguardo. Apri **Terminale** e usa uno dei comandi qui sotto. **Stabile** usa 0,35 Hz. **Reattivo** usa 0,75 Hz. Il menu **Webcam** mostra il valore in uso.

```sh
open -n "/Users/mnbrain/Applications/Sguardo.app" --args --pointer-filter stabile
open -n "/Users/mnbrain/Applications/Sguardo.app" --args --pointer-filter reattivo
```

Esegui un comando per volta. Ogni sessione sperimentale richiede una nuova calibrazione, conservata solo in memoria. Per tornare alla taratura di serie e al profilo salvato, chiudi l’app e riaprila normalmente.
