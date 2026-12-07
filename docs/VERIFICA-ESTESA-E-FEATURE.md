# Verifica estesa e decisioni sulle prossime funzioni

7 dicembre 2026. Seguito di [audit pipeline](AUDIT-PIPELINE-2026-12-07.md) e [prompt DeepSeek](PROMPT-DEEPSEEK-PROSSIMA-ITERAZIONE.md). Revisione su codice attuale e piccole prove Swift in directory temporanea.

## Nuove prove

| Esito | Evidenza | Criterio di accettazione |
|---|---|---|
| Verifica movimento instradata alla calibrazione | **Riprodotto sul Model.** Avvio della verifica con foreground attivo. Invio di 38 osservazioni con 12 feature valide a 30 Hz. Risultato: movimento 0 campioni, calibrazione 13, movimento ancora attivo. La guardia in Model.swift:641 precede il ramo movimento a riga 667. | Ogni osservazione raggiunge il destinatario previsto. Avvio, fine, annullamento, perdita segnale, ritorno dalla sospensione e cambio finestra attraversano lo stesso ingresso usato dal live. |
| Un occhio fermo passa come movimento valido | **Riprodotto in GazeCore.** Bersaglio in movimento per 60 campioni a 30 Hz, stima fissa a (0,50, 0,52). Risultato valido, 0 ms e residuo 0,0376. MotionCheck.swift:73–76 applica una soglia al quadrato dell’errore diviso per la distanza, quindi una traccia ferma può superarla. Una sola passata a velocità costante confonde anche ritardo e bias orizzontale. | Rigettare traccia ferma, rumore disaccoppiato, dropout elevato e stima al limite della ricerca. Usare percorso bidirezionale con tempo del bersaglio indipendente dai frame. Stimare scostamento e ritardo distintamente. Separare risposta umana da latenza software misurata con timestamp. |
| I test di composizione non isolano la persistenza | **Riscontro da codice.** Checks/Composition/main.swift:7–21,170–181 modifica UserDefaults.standard. Model.swift:161 legge il profilo condiviso e righe 593–599 lo possono riscrivere quando il tempo simulato supera l’intervallo. Il richiamo da receive è a riga 615. Il percorso di PersonalStore è fisso (PersonalModel.swift:160–163). Il risultato può dipendere dal profilo locale e un test può lasciarvi dati sintetici. | Clock, preferenze, calibrazione, profilo e logger in percorso temporaneo per test. Test di non interferenza con due run parallele, preferenze preesistenti e simulazione oltre 60 secondi. Nessun accesso al profilo utente nel test. |
| Esc ingerito nell'intera app | **Riscontro da codice.** App.swift:38–43 restituisce nil a Esc anche quando non è in calibrazione. Impatto sulla chiusura di dialoghi ed editing da verificare nella UI. | Esc viene gestito dal flusso attivo soltanto quando serve. Testare scheda impostazioni, menu, annullamento calibrazione e annullamento movimento. |

## Xcode e verifica dal vivo

Sul Mac risulta attiva la toolchain Command Line Tools. Xcode non è emerso nelle cartelle Applicazioni controllate né nell’indice Spotlight. xcodebuild e xctrace non sono disponibili con la configurazione attuale. Lo spazio disponibile riportato da df è 11 GiB. La verifica attuale può proseguire con swiftc e replay. Xcode aggiunge XCTest e Instruments, utili per misurare Vision, ritaglio e ridisegno SwiftUI sulla stessa sessione. L’installazione richiede verificare lo spazio effettivo e la versione compatibile. [Strumenti Xcode](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference) · [Time Profiler](https://developer.apple.com/documentation/Xcode/analyzing-cpu-profiles-with-call-tree-views)

## Tre funzioni da discutere

| Funzione | Uso concreto | Prova di valore |
|---|---|---|
| **Prova guidata di 90 secondi** | L’utente guarda bersagli fissi, segue due passate in direzioni opposte, legge, poi scrive una frase. Ottiene un riepilogo di quale condizione causa errori, con esportazione numerica facoltativa. | Confrontare stesso Mac e ripetizioni, misurando tasti riusciti, errori, timeout, jitter, ritardo e perdita segnale. La prova deve riconoscere una traccia ferma. Costruirla appena ripristinato il flusso movimento. |
| **Correzione e ripresa in un passaggio** | Dopo un errore, Annulla ripristina gruppi e posizione nel flusso. Il tasto di recupero mantiene una posizione riconoscibile anche mentre il segnale peggiora. | Contare le fissazioni per correggere un carattere o un gruppo e proseguire. Verificare che un cambio pagina non confermi il tasto sotto uno sguardo fermo e che la bozza rimanga intatta. |
| **Composizione assistita dal contesto** | Seleziona la conversazione WhatsApp o ChatGPT, acquisisci la finestra su richiesta, poi scrivi una bozza libera con suggerimenti basati su contesto e testo già composto. | Prova una risposta WhatsApp e un prompt ChatGPT scritti solo con lo sguardo dopo il setup. Verifica risparmio di fissazioni, possibilità di correggere, provenienza del contesto e inserimento nella finestra attesa. |

La prova guidata di 90 secondi e Annulla e continua sono approvati. La priorità di prodotto è comporre messaggi e prompt originali con l’aiuto della schermata. Le frasi rapide personali escono dalla roadmap.
