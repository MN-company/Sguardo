# Verifica, scelte e limiti — 6 dicembre 2026

## Verifica MacGaze

Ispezionato il repository pubblico AACTools/MacGaze al commit `d2895fd0f67acbb069498f6be8e3f11dac6e3ff5` (clone riuscito).

La licenza corrente è **MPL-2.0**, non MIT. Il README attribuisce licenze separate ai modelli e ai componenti esterni: non equivalgono alla licenza del progetto. Sguardo è un'implementazione indipendente e non incorpora quei file o pesi.

Le metriche pubblicate descrivono un video registrato con quattro direzioni, non una sperimentazione di digitazione. La media aritmetica dei quattro errori tabulati è **0,121**, non 0,081. Ricalcolando le distanze euclidee dalle coordinate arrotondate, la media è circa **0,130**. Mancano video di valutazione, dati per partecipante, intervalli di confidenza, dettagli sufficienti sulla separazione calibrazione/test e misura della deriva nel tempo. Questi numeri non dimostrano drift né precisione generalizzabile.

La compilazione pulita è fallita per la dipendenza locale `../gazebridge`. Il successivo clone pubblico di AACTools/GazeBridge ha restituito “Repository not found”. Potrebbe essere privato, rinominato o rimosso; non stabilisce quale causa. Non eseguito lo script di setup, che installa strumenti e scarica binari/modelli. Riproduzione delle metriche non riuscita; non eseguito il tracking MacGaze.

Fonti fissate al commit:

- [README](https://github.com/AACTools/MacGaze/blob/d2895fd0f67acbb069498f6be8e3f11dac6e3ff5/README.md)
- [LICENSE](https://github.com/AACTools/MacGaze/blob/d2895fd0f67acbb069498f6be8e3f11dac6e3ff5/LICENSE)
- [Package.swift](https://github.com/AACTools/MacGaze/blob/d2895fd0f67acbb069498f6be8e3f11dac6e3ff5/Package.swift)

### Verifica degli artefatti pubblici

Un nuovo clone del ramo principale ha restituito lo stesso commit. Il README e il file LICENSE indicano MPL-2.0; la descrizione breve del repository riporta MIT. La directory `Data/Evaluation` contiene soltanto `.gitkeep`. Una richiesta Git senza credenziali al repository GazeBridge ha chiesto autenticazione.

La release `v0.1.0-assets` contiene il modello Core ML compilato, il modello Face Landmarker e la libreria MediaPipe. Ho scaricato e verificato l’integrità ZIP di `blazegaze.mlmodelc.zip` (SHA-256 `95663b6961616968d72b253934efd2393b73c325a0385dcba2d32f3c376561ac`). Gli artefatti della release non comprendono l’app MacGaze, GazeBridge né dati di valutazione. Le metriche MacGaze restano dichiarazioni upstream e il replay BlazeGaze di Sguardo misura una pipeline distinta. [Release ufficiale](https://github.com/AACTools/MacGaze/releases/tag/v0.1.0-assets)

## Tracking implementato

AVFoundation seleziona esclusivamente il tipo di webcam integrata. Frame BGRA 640×480, coda seriale, scarto dei frame tardivi, nessun parallelismo illimitato. Vision ricava occhi e pupille stimate. MediaPipe è disponibile come tracker locale sperimentale. Si usano le coordinate delle pupille rispetto ai contorni oculari e sei regressori di posa/posizione/scala. Si rifiutano più visi, occhi troppo chiusi, pose estreme e osservazioni vecchie oltre 250 ms.

**Limite decisivo:** Vision fornisce landmark stimati, non una misura affidabile dell'iride come un dispositivo IR. Il sistema può non distinguere sufficientemente lo sguardo dai movimenti del viso. Compilare questa pipeline non dimostra che l'utente possa scrivere con gli occhi. In alcune condizioni il risultato corretto sarà il rifiuto della calibrazione.

La regressione ridge apprende una mappa affine con regressori della testa da nove medie di fissazione. Ci sono 11 coefficienti per asse e soltanto nove posizioni: la regolarizzazione rende il problema risolvibile ma non rende identificabili tutti gli effetti della posa. Non è un modello geometrico 3D né una prova di invarianza della testa. Occorre ampliare il protocollo con pose controllate per validare la compensazione.

La verifica successiva usa cinque punti in posizioni differenti, nella stessa sessione. Misura RMSE e massimo errore delle medie delle fissazioni e la massima dispersione RMS all’interno delle fissazioni. È separata dal fit, ma non costituisce un test su altri utenti, giorni o dispositivi. Con una sola regione sotto soglia, la verifica ripete quel punto una volta. Una calibrazione superata può essere salvata in locale in un profilo per tracker e ricontrollata su due punti all’avvio.

## UX e selezione

Quattro regioni grandi e fisse, margini, zona neutra superiore. Se la verifica ha RMSE inferiore a 0,065, errore massimo inferiore a 0,085 e dispersione massima inferiore a 0,035, cinque fissazioni aggiuntive verificano i bersagli della griglia compatta. Se passano, la pagina Scrivi mostra otto gruppi più una cella di navigazione in una griglia 3×3. Altrimenti usa il fallback gerarchico a quattro regioni. Il layout viene scelto alla calibrazione, non cambia durante una fissazione e non riordina le lettere. Dwell e soglie probabilistiche dipendono dall’incertezza. Le soglie sono progettuali e richiedono validazione con utenti.

La selezione integra una gaussiana isotropa entro i limiti del riquadro, con soglia sulla massa assoluta e margine sul secondo candidato. L'incertezza combina errore di validazione e dispersione recente. È una **euristica**, non una probabilità calibrata statisticamente; usa coordinate normalizzate per asse e non gradi visivi. Durante saccadi la dispersione aumenta e rallenta la selezione. Il filtro adattivo attenua jitter ma non corregge bias o drift.

Dwell iniziale circa 0,9–1,5 s secondo incertezza, 1,3 s per riprendere dalla pausa. Dopo una scelta serve un rilascio nella zona neutra di almeno 300 ms. Dopo perdita del viso, campioni vecchi o posa fuori intervallo, la selezione richiede nuovamente il rilascio. Le regioni incerte non valgono come rilascio. Ciascun cambiamento di pagina conserva il blocco: nessun click in cascata sul nuovo layout.

T9 conserva la probabilità relativa tra i due gruppi della coppia scelta nel fallback, oppure la distribuzione sugli otto gruppi nel layout compatto. Le altre coppie nel fallback hanno una probabilità minima: non è un beam decoder completo di traiettorie. Il suggeritore è un piccolo lessico italiano con contesti bigramma e associazioni semantiche esplicite (per esempio sete → acqua/bere), completamente locale. Offre suggerimenti semantici minimi e trasparenti, **non un modello semantico generativo**. Il vocabolario limitato è aggirabile con la selezione gerarchica letterale. Nessuna riscrittura o invio automatico.

L'inserimento usa l'attributo AXSelectedText sulla destinazione esplicitamente selezionata e richiede conferma distinta. Non supporta ogni app e non verifica il rendering finale. Il sistema può richiedere un assistente per i permessi e la predisposizione del campo destinazione. La scrittura interna è utilizzabile con il solo sguardo dopo configurazione, se il tracking supera la verifica; l'intero ciclo di installazione e uso del computer non è reso indipendente dal mouse.

## Simulazioni: interpretazione

Il benchmark usa 900 campioni a 30 Hz per scenario, bersaglio fermo e rumore uniforme indipendente, con seme 42. Bias costante, jitter e drift lineare sono sintetici in coordinate normalizzate. `correct_region_rate` misura una soglia di massa su un singolo riquadro: non misura parole corrette, Midas Touch, dwell completati o velocità dell'utente. Il rapporto allegato contiene valori effettivamente ottenuti dall'eseguibile.

Il filtro dovrebbe ridurre il jitter, ma un filtro da solo non elimina l'errore sistematico o una deriva lenta. Non si applica autocalibrazione implicita sulle selezioni: assumere che la scelta fosse corretta rischia di rinforzare gli errori. La ricalibrazione è esplicita. Una verifica rapida può correggere una traslazione quando due fissazioni note concordano. L’intervallo di posa blocca alcuni cambiamenti visibili, mentre la misura su due punti lascia da verificare il resto dello schermo.

## Prove hardware ancora necessarie

Nessun test webcam con persona, nessun permesso concesso per conto dell'utente, nessun testo inserito in altre app durante questa sessione. Nessuna misura di FPS Vision, latenza end-to-end, accuratezza o parole/minuto. Nessuna promessa di precisione o usabilità quotidiana.

Protocollo successivo: almeno tre sessioni per persona, occhiali e luce variabili; fissazioni indipendenti e tempi marcati; RMSE e percentile 95 per asse, dropout e latenza; ripetere a 5/15/30 minuti e con rotazioni/traslazioni note della testa. Prova di copiatura con testo inedito, errori corretti/non corretti, parole/minuto nette, attivazioni involontarie/minuto, numero di annullamenti e fatica riportata. Confrontare versione a quattro regioni e otto gruppi solo dopo superamento della calibrazione. Registrare metriche aggregate soltanto con consenso, senza video per impostazione predefinita.

Obiettivi iniziali da validare, non risultati: meno di una selezione involontaria ogni dieci minuti; completare una frase con correzione e pausa senza mouse; disponibilità di tracciamento oltre 90% in condizioni concordate. Nessun obiettivo di velocità è presentato come prestazione acquisita.

## Verifiche automatiche effettivamente svolte

Ambiente: Apple Silicon arm64; Swift 6.2.3; SDK macOS 26.2; toolchain Command Line Tools. Xcode completo non disponibile nel percorso attivo.

La prima esecuzione di `swift test` non ha potuto caricare XCTest. La suite XCTest è mantenuta nel progetto, ma **non** viene dichiarata passata. Per rendere le verifiche riproducibili nello stesso ambiente sono stati aggiunti controlli autonomi compilati con `swiftc -O`, senza dipendenze da framework di test.

`reports/checks.txt` contiene **55 controlli passati**: calibrazione affine e punto indipendente, regolarizzazione differenziale (penalità ridotta sulle feature oculari e più forte sulla posa per evitare overfitting su 9 punti), input non valido, avvio senza rilascio, attivazione unica, cambio pagina con regione incerta, rilascio e riattivazione, reset dopo dropout, probabilità ai bordi, decodifica T9, lessico esteso senza duplicati, contesto e associazioni semantiche, verifica deriva a due ancore, gate di controllo oculare rispetto alla sola posa, diagnostica tracking e riduzione del jitter. Questi controlli coprono il nucleo matematico, il lessico e il dwell; non l'inferenza su immagini né tutti i percorsi dell'interfaccia.

La simulazione stazionaria in `benchmark.csv` ha misurato:

| Scenario sintetico | RMSE grezzo | RMSE filtrato | Campioni nella regione secondo soglia |
|---|---:|---:|---:|
| Jitter | 0,083725 | 0,040448 | 100% |
| Bias | 0,123214 | 0,120557 | 100% |
| Drift | 0,119347 | 0,114525 | 100% |
| Combinato | 0,178062 | 0,160897 | 93,89% |

La simulazione di composizione usa `swift run -c release gaze-bench --e2e` sulla frase «ciao come sto». Il [CSV](benchmark-e2e.csv) distingue una scelta sbagliata da un timeout e interrompe la frase al primo errore.

| Scenario sintetico | Layout | Parole | Tempo simulato | Parole/minuto | Scelte errate |
|---|---|---:|---:|---:|---:|
| Segnale pulito | Compatto | 3/3 | 29,3 s | 6,14 | 0 |
| Jitter | Quattro regioni | 3/3 | 54,6 s | 3,30 | 0 |
| Scostamento moderato | Quattro regioni | 3/3 | 55,1 s | 3,26 | 0 |
| Scostamento orizzontale del 30% | Quattro regioni | 0/3 | 1,6 s | 0 | 1 |
| Lettura con sguardi brevi | Quattro regioni | — | 60,0 s | — | 0 |

Il jitter scende di circa il 52% nel generatore artificiale; il risultato non implica la stessa riduzione sui frame della webcam. Le WPM sintetiche e lo 0 di attivazioni involontarie misurano esclusivamente il modello matematico con rumore sintetico e sguardi brevi da 0,27 s, **non** una sessione umana reale davanti alla webcam.

Iterazioni effettuate: implementazione del nucleo; verifica del blocco anti-ripetizione; aggiunta del rilascio obbligatorio anche all'avvio e dopo perdita del tracking; separazione della verifica dal fit; scelta del layout alla calibrazione; controlli della destinazione e conferma distinta dell'inserimento; regolarizzazione differenziale occhi/posa; normalizzazione verticale dell'occhio ancorata alla larghezza per ridurre la sensibilità all'ammiccamento; espansione del lessico locale e del grafo semantico; anello di avanzamento sul bersaglio di calibrazione/deriva; simulazione E2E e test Midas Touch in `gaze-bench`. Gli esiti reali webcam e inter-app rimangono da misurare.

Build Release arm64 compilata e firma del bundle verificata. In una precedente build della stessa iterazione è stata verificata la finestra demo reale: scelta di «ciao», composizione visibile e annullamento, con tastiera e controlli di Accessibilità. La prova webcam con una persona, i dialoghi dei permessi e l’effettivo inserimento in TextEdit sono ancora da verificare. [Guida alla prova](PROVA-SUL-MAC.md) · [Controlli di composizione](composition-check.txt)

L’eseguibile associato a questa verifica della firma ha SHA-256 `3624785501d1f2737164776764aa1a71634a5e009be47a810d95ee2e2abc1d23`.

## Revisione 7 dicembre 2026 — tremolio, snap, calibrazione robusta

### Tremolio residuo

La causa era nel filtro, non nei sensori: il vecchio `AdaptiveFilter` apriva il cutoff con una
velocità calcolata sulla differenza fra frame consecutivi. A riposo quella differenza è rumore,
quindi il filtro si apriva proprio quando doveva restare chiuso e il tremolio arrivava
all'uscita. Il filtro ora è **mediana di tre + filtro one-euro** con derivata smussata e soglia
di rumore: un campione isolato non muove il puntatore, un movimento vero lo segue.

Misure sul banco sintetico (30 fps, rumore ±3% più deriva lenta; vecchio filtro copiato
verbatim nel banco di confronto):

| misura | vecchio | nuovo | lettura |
|---|---|---|---|
| jitter rimosso su fissazione reale | 73% | **77%** | meno tremolio |
| jitter rimosso con rumore bianco (RMS 0,0836) | 69% | 54% | **il vecchio era più liscio qui** |
| latenza saccade entro 2% | 15 frame (0,5 s) | **6 frame (0,2 s)** | il puntatore non "tira" più contro gli occhi |
| spike isolato sull'uscita | 0,0000 | 0,0000 | invariato |

Il vecchio filtro era quindi più liscio a riposo ma ritardava di mezzo secondo: è quello che si
percepisce come tremolio, perché il puntatore continua a muoversi dopo che l'occhio si è fermato.
Il compromesso scelto privilegia la latenza; il residuo a riposo è 0,039 contro 0,026, su
entrambi una frazione di punto percentuale dello schermo.

Il tremolio misurato a schermo è mostrato in Impostazioni → Diagnostica.

### Rilascio senza tornare in alto

Il rilascio non richiede più lo spostamento nella zona neutra: la selezione successiva si arma
quando lo sguardo si allontana dal punto della scelta precedente, con soglia adattata al
tremore misurato (minimo 5,5%, massimo 16% dello schermo). La zona neutra resta una via di
rilascio facoltativa ed è ancora obbligatoria per la primissima attivazione di una sessione e
dopo una ripresa esplicita, così un avvio non può far scattare un tasto da solo.

### Snap magnetico

Raggio di presa = 55% del lato minore del tasto; raggio di rilascio = 105%. Il margine fra i
due è l'isteresi: il puntatore non salta fra due tasti vicini. Lo snap memorizza la
**geometria** del tasto trattenuto, non il suo indice, perché il menu ha quattro tasti e la
griglia di lettere nove: trattenere "indice 2" avrebbe spostato il puntatore in un'altra parte
dello schermo a ogni cambio pagina. Dopo ogni attivazione lo snap viene rilasciato, così il
tasto successivo va guadagnato nella sua posizione.

### Bug trovati e corretti durante la verifica

1. **Attivazione su tasto attraversato**: il dwell contava anche mentre lo sguardo era in
   viaggio e poteva scattare su un tasto solo attraversato. Ora l'attivazione richiede sguardo
   fermo, e la geometria del magnete deve concordare con la probabilità dei riquadri.
2. **Snap bloccato sull'indice sbagliato** dopo un cambio di layout (vedi sopra).
3. **Finestra Impostazioni scambiata per la tastiera**: `NSApp.windows.first` poteva essere la
   finestra Impostazioni, che veniva portata a livello flottante e usata come riferimento per
   la geometria; ora la finestra tastiera ha un identificatore e i ridimensionamenti delle
   impostazioni non invalidano più la calibrazione.
4. **Prompt Accessibilità assente**: per una build firmata Apple Development ma non notarizzata
   macOS non aggiunge l'app al pannello. Impostazioni spiega il passo `+` e apre il pannello;
   il bundle ora è installato a un percorso fisso (`~/Applications/Sguardo.app`).

### Calibrazione

- Ridge scelto per GCV su griglia, invece del valore fisso 0,02.
- Huber iterato (4 passate, delta 0,02) per ridurre il peso di un punto raccolto male.
- Ritentativo di **un solo** punto di calibrazione se il residuo supera 3,5× la mediana.
- Pena differenziata mantenuta: intercetta ~0, occhi piccoli, posa forte.
- Versione algoritmo portata a **6**: le calibrazioni vecchie vengono invalidate e richieste di nuovo.

Misure sui test: con un punto contaminato a +0,35/+0,30 il fit robusto tiene l'errore di
validazione a 0,019 contro 0,157 del fit classico; su dati puliti resta a 0,002.

## Revisione indipendente — difetti trovati e chiusi

Un verificatore esterno ha stressato il codice senza poter modificare il progetto. Ogni
difetto è stato riprodotto prima della correzione e riprodotto di nuovo dopo.

**1. Doppio scatto con lo sguardo fermo in zona neutra** (grave, utente reale). Il magnete
tiene il puntatore nel tasto fin dentro la zona neutra, quindi `isNeutral(g)` era falso e lo
stesso tasto si ri-attivava. Ora il neutro si valuta **solo sul punto grezzo**, e un tasto
resta bloccato finché lo sguardo non esce dal suo riquadro. Misurato: 1 attivazione invece
di 2, anche con un nudge di 0,06 dentro lo stesso tasto.

**2. Snap disattivato restava attivo.** `pull = 0` spegneva l'attrazione ma non il blocco
sul bordo del tasto: il puntatore restava agganciato con scarto fino a 0,35. Ora `pull == 0`
è un pass-through esatto: scarto 0,0000, nessuna cattura.

**3. Artefatti di 2 frame passavano il filtro.** Con mediana di 3 un blink di due campioni
spostava il puntatore di 0,10. Con mediana di 5: 0,000 per uno e due frame, 0,049 per tre,
e un salto reale di mezzo schermo arriva comunque in 7 frame.

**4. `Dwell` poteva ri-attivare in loop la stessa chiave** se il chiamante continuava a
dichiarare `released = true` senza che lo sguardo si muovesse: 12 attivazioni in 10 s. Ora
una chiave resta bloccata finché lo sguardo non ne esce davvero, e uscire e tornare è
permesso (ripetere una lettera funziona senza tornare in alto).

**5. `fitRobust` accettava lambda non finiti** e restituiva un modello tutto zero con
`ok = true`. Ora la griglia viene filtrata (`isFinite` e `> 0`).

**6. `predict` poteva restituire `inf`** con coefficienti finiti enormi e feature grandi: un
file di calibrazione corrotto ma "finito" avrebbe avvelenato la sessione. Ora il risultato
viene rifiutato se non finito.

Correzioni non necessarie, confermate sane dal verificatore: round-trip `Codable` di
`Calibration` con `CodingKeys` private; assenza di divergenza del filtro con `dt` estremi,
timestamp duplicati o fuori ordine, gap lunghi, NaN; nessuna trappola permanente dello snap
in 400 traiettorie arbitrarie.

Test aggiunti: 92 controlli core (dieci nuovi su questi difetti) e le due suite di
composizione, tutte verdi. Le selezioni sbagliate nel banco end-to-end restano zero anche
con bias al 6%.

## Ciclo 7 dicembre — roadmap e difesa dalla stanchezza

Aggiunti `docs/ROADMAP.md` (fasi con criteri di accettazione) e
`Sources/GazeCore/SessionQuality.swift`.

**Fatto misurando, non stimando:** Vision costa **4,0 ms** mediana per frame (p95 21,6 ms) e
regge 30 fps sostenuti su questa macchina. Il frame rate non è il collo di bottiglia: lo è la
precisione dei landmark. Questo ha riordinato la roadmap: niente rincorsa ai 60 fps, prima la
qualità della calibrazione e poi i canali ridondanti.

**Difesa dalla stanchezza.** `SessionQuality` misura tremore mediano, tasso di errori ricavato
dalle correzioni (un annullamento marca la selezione precedente come sbagliata) e secondi per
scelta. Da questi ricava uno stato — regolare, affaticamento, verifica deriva, ricalibrare — e
allunga i fissaggi fino a +45%. Il limite è deliberato: oltre, attendere non aiuta più e
rallenta soltanto. Il tempo torna corto appena il tremore cala (recupero 5× più rapido
dell'insorgenza), così una buona calibrazione non resta penalizzata.

Impostazioni mostra lo stato con un colore, le misure grezze e un pulsante per la verifica a
due punti quando serve. Nulla cambia il significato di un fissaggio: cambia solo quanto dura.

**Interfaccia.** `Board.body` era un'unica espressione che il type-checker rifiutava; separata
in `calibrationLayer`, `keyboardLayer`, `composition`, `hintLine`, `statusLine`, `tileView`,
`pointerView`. Stessa resa, compilazione di nuovo veloce, e ogni pezzo ora è testabile e
leggibile.

Test: 103 controlli core (11 nuovi sulla stanchezza), 2 suite di composizione, zero warning.

## Risoluzione, 13 punti, traiettoria — 7 dicembre

**Risoluzione: 720p, non 1080p.** Misurato su questa macchina: Vision costa 4-7 ms a 640×480,
10-16 ms a 1280×720, 22-65 ms a 1920×1080. Il budget a 30 fps è 33 ms, quindi 1080p non
lascia spazio al secondo passaggio. I pixel extra **vengono usati** (occhio 110 px a VGA,
333 px a 1080p), ma 720p raddoppia già i pixel sulla pupilla e ci sta con margine.

**13 punti, non 14.** Griglia 4×3 più la zona neutra, strettamente regolare. Su un utente
sintetico con mappatura non lineare e rumore per fissazione: 9 punti davano 1,39% di RMSE
su posizioni non viste, 12 davano 1,11%, 13-14 davano 0,85%, 25 davano 0,70%. Il salto da 13
a 25 costa 12 fissaggi in più (~26 s) per 0,15%: non vale. Una griglia regolare batte una riga
7×2 a parità di punti (0,85% contro 1,11%): conta la copertura, non il numero.

**Traiettoria: sì, ma come diagnosi.** Con una latenza di 80 ms i punti statici mostrano
**zero** errore (a sguardo fermo il ritardo non è osservabile) mentre il movimento costa
**2,7%** dello schermo. Quindi il test misura qualcosa che nessun numero di punti statici può
vedere. Implementato in `MotionCheck`: una passata orizzontale di 1,6 s, fit di un solo
parametro (la latenza), e il risultato riportato in millisecondi. Verificato che recuperi
80 ms e 150 ms esatti su dati sintetici.

Deliberatamente **non** compensa il ritardo spostando il puntatore: la prima versione lo
faceva e sbagliava più spesso di quanto indovinasse, perché la latenza non è qualcosa che si
"anticipa" — quando il frame arriva, l'occhio si è già mosso. Il numero serve a scegliere un
profilo di cattura più veloce, non a nascondere il problema.

UI: Calibrazione → Verifica movimento, e la schermata mostra un punto che attraversa la
tavola invece dell'anello statico.

## Fase 7 e 8.1 collegate — 7 dicembre

**Self-healing in funzione.** `HealthFlow.swift` collega `HealthMonitor` al flusso reale:
quattro sonde alimentate a ogni frame, pianificatore che sceglie la riparazione meno invasiva,
e una regola dura — non si ripara mai a metà parola (`pending` non vuoto, pagina di conferma,
calibrazione in corso, verifica deriva).

Le riparazioni sono sei, dalla più economica: ricarica impostazioni, ritocco snap, verifica
deriva, ricalibrazione, riavvio camera, modalità degradata. Ognuna scrive nel log cosa ha
fatto e perché.

**Regola di reversibilità, misurata.** Dopo 20 secondi l'app confronta lo stato di salute
prima e dopo. Se non è migliorato, il ritocco dello snap viene annullato. Una "riparazione" che
non si vede nei numeri non è una riparazione: è un cambiamento che l'utente si tiene.

**Apprendimento locale.** `PersonalModel` è l'intera superficie di ciò che l'app può ricordare:
banda di tremore, fissaggio preferito, parole nuove, bias di deriva. Niente immagini, niente
landmark, niente testo composto. Verificato ispezionando il file reale:

```
{"version":1,"learnedWords":[],"tremor":{"calm":0.012,...,"samples":0},
 "dwell":{"samples":30,"preferred":0.667},"driftX":-0.0599,"driftY":0.0349}
```

Nessun campo immagine, landmark o testo. Il fissaggio preferito si è già adattato a 0,67 s dai
30 campioni dei test.

**Limiti scritti nel codice.** Il fissaggio appreso non esce mai da 0,55-1,10 s; le parole non
superano 200; la deriva non si muove oltre 15% dello schermo; un modello con testo libero,
bande di tremore invertite o versione futura viene **rifiutato intero**, non letto in parte.

Test: 163 controlli core (19 nuovi su apprendimento e self-healing), 2 flussi di composizione.

## Logging estensivo, tastiera contestuale, tracking delegato — 7 dicembre

### Logging

`DiagnosticLog` sostituisce il vecchio logger opt-in (2 MB, solo eventi che qualcuno si
ricordava di scrivere). Ora è **sempre attivo**, cinque livelli, undici categorie, rotazione a
1 MB × 12 file con cancellazione dei più vecchi. Scrive su coda seriale: non blocca mai il
frame. Nessuna API `log(String)`: si passano solo campi nominati, così una frase composta non
può finire nel log per sbaglio.

Strumentati i punti che prima fallivano in silenzio: ogni guard di `receive` che rifiuta un
frame ora scrive motivo, età, qualità; ogni selezione scrive masse, margine, punto grezzo,
filtrato e snappato; ogni dwell interrotto scrive perché; le riparazioni scrivono causa ed
esito. Verificato sul file reale: `log_opened`, `foreground`, e righe JSON leggibili.

### Tastiera contestuale

L'intuizione è quella giusta: scrivere lettera per lettera costa 7-9 s per parola, ma la
maggior parte dei messaggi che una persona con soli occhi deve mandare sono **risposte**, e una
risposta è una conferma. Da qui "Rispondi": legge la finestra davanti, la passa all'OCR di
Vision, e chiede una proposta al modello on-device di Apple.

Misurato su questa macchina: **Apple Intelligence disponibile**; prima risposta 10,8 s
(caricamento del modello), poi **2,3 s**. OCR di una finestra intera sotto il secondo.

Tre regole nel codice: propone e non invia mai (l'inserimento resta un gesto esplicito);
cita e non inventa (istruzioni vincolate al testo letto, e "NESSUNA" è una risposta valida);
funziona anche senza Apple Intelligence, con risposte minime derivate solo da ciò che è
visibilmente una domanda.

La tastiera a gruppi resta: il root ora è Rispondi, Scrivi, Correggi, Sistema. Nessuna
capacità tolta, una aggiunta.

### Test riscritti

Il cambio di root ha rotto i test di composizione, e la causa vera era che navigavano con
indici memorizzati (`3, 2, 3, 0`). Riscritti per **destinazione** anziché per indice: ora
dicono cosa deve succedere, non quale tasto premere. È la stessa lezione del revisore, applicata
ai test invece che al codice.

## Tracking: audit del subagente, verificato sui video reali — 7 dicembre

Il subagente ha consegnato una diagnosi e una patch. L'ho verificata invece di applicarla, e
la verifica ha cambiato la conclusione.

**Cosa ha detto il subagente.** La distorsione verticale nasce dal floor `max(h, 0.35w)` nella
normalizzazione dell'occhio: guardando giù la palpebra si chiude, il denominatore si blocca e
il rapporto si comprime in modo non lineare. Simulazione: RMSE 5,53% → 1,67%.

**Cosa dice il video reale (EOTT P01, 3678 campioni d'occhio).**

| Misura | Risultato |
|---|---|
| Il floor `0.35` si attiva | **0 volte su 3678** (aspect mediano 0,267, massimo 0,350) |
| Correlazione apertura palpebrale ↔ sguardo verticale | **−0,67** |
| Correlazione landmark pupilla ↔ sguardo verticale | −0,43 |
| Correlazione pitch della testa ↔ sguardo verticale | 0,00 |

Due conclusioni opposte. **La diagnosi del meccanismo è sbagliata**: il floor non entra mai,
quindi la vecchia formula era già lineare nell'offset. La patch proposta, da sola, non
cambierebbe nulla. **Ma la sua intuizione di fondo è giusta**: la palpebra è il segnale più
forte, più della pupilla. Il difetto non era nella normalizzazione, era nella **feature
mancante**.

**Cosa ho applicato.** La 12ª feature: apertura palpebrale come regressore separato. Confronto
sugli stessi video, punti di verifica tenuti fuori dal fit: 35,39% → **33,41%**, un 6%
relativo. Poco, ma misurato e nella direzione giusta. (L'errore assoluto è alto perché quei
video non sono una sessione Sguardo valida: la posa del viso è lontana dai punti di calibrazione.
Serve una sessione dal vivo per un numero credibile.)

**Tre bug reali trovati durante la verifica, tutti miei.**

1. **`bestGCV` non veniva azzerato** fra le iterazioni Huber: alla seconda nessun λ poteva
   battere il punteggio precedente, `chosen` restava falso e `fitRobust` falliva. L'app
   rispondeva riavviando la calibrazione. Riprodotto e corretto con test dedicato.
2. **La baseline era costruita con `0..<11`** mentre le feature erano 12: il vettore risultava
   una colonna più corto, la guardia di posa indicizzava fuori e **ogni frame veniva rifiutato
   come "testa mossa"** — tracking totalmente morto, in silenzio. Il test di composizione lo ha
   trovato in un minuto.
3. **La guardia di posa usava `suffix(6)`**: con la palpebra aggiunta, confrontava anche quella,
   e chi guardava in basso risultava "testa mossa". Ora nomina gli indici.

**Contratto esplicito.** `FeatureLayout` dichiara conteggio, intervallo di posa e indice della
palpebra in un solo posto. Baseline, penalità, guardia di posa e test leggono da lì: un numero
sbagliato non può più nascondersi in un punto solo.

**Versione algoritmo 7**: i profili con 11 colonne vengono rifiutati interi, non letti male.

Test: 168 core, 2 composizione, zero warning. App v0.2.0 (202612071720).
