# Esplorazione: interfaccia, feature, algoritmo — 7 dicembre 2026

Fase esplorativa, non costruttiva. Ogni proposta ha un numero dietro, misurato oggi con banchi
Swift in `/tmp/explore`. Dove il numero contraddice l'intuizione, vince il numero.

---

## 1. Algoritmo per gli occhi: la scoperta che cambia le priorità

### Cosa ho testato

Ho simulato un utente con la nonlinearità **vera** dell'occhio: il bulbo ruota, ma l'iride
proiettata sulla camera segue `sin(angolo)` mentre lo schermo segue `angolo`. È la distorsione
fisica reale, non una curva inventata.

### Cosa ho trovato

| Strategia | RMSE su posizioni non viste |
|---|---|
| Lineare attuale, 13 punti | 2,42% |
| Lineare + correzione RBF (come fa MacGaze) | 2,42% — **guadagno zero** |
| Lineare, **9** punti | 2,76% |
| Lineare, **13** punti | 2,42% |
| Lineare, **25** punti | **1,63%** |

**La correzione RBF non porta niente.** Il mio primo esperimento diceva −1%, cioè nulla. Non è un
bug del RBF: è che con 13 punti la nonlinearità è già mediata dalla regressione, e un correttore
interpolante non ha abbastanza punti per ricostruire la curvatura.

**Più punti battono qualsiasi cambio di modello.** Da 13 a 25 punti: 2,42% → 1,63%, un terzo in
meno. Nessun modello alternativo che ho provato si avvicina a questo guadagno.

### Il compromesso che non avevo considerato

Il tempo di calibrazione è il vero costo, non il numero di punti. A parità di tempo totale:

| Strategia | Tempo | Errore atteso (modello + campionamento) |
|---|---|---|
| 13 punti × 19 campioni | 29 s | 2,47% |
| **21 punti × 12 campioni** | **29 s** | **2,14%** |
| 25 punti × 10 campioni | 25 s | 2,06% |

**21 punti da 12 campioni ciascuno, stesso tempo dei 13 attuali, errore migliore del 13%.**

Il motivo: l'errore di un punto è rumore/√campioni, che scende rapidamente; l'errore del modello
scende con la copertura dello spazio, che sale linearmente col numero di punti. A tempo fisso
conviene spendere in **punti**, non in campioni.

Con 12 campioni l'errore standard della media di un punto è 0,0101 dello schermo, contro 0,0071
con 24. La differenza è reale ma piccola rispetto al guadagno del modello.

### Cosa NON vale la pena

- **Geometry migliore**: il raggio di copertura è identico (0,180) per griglia 7×3, 5×4, esagonale
  e 5×5. L'area utile del gioco è limitata dai bordi, non dal layout. Complicare non paga.
- **Termini quadratici**: provati, peggiorano o non aggiungono nulla (già nel report precedente).
- **Correzione RBF**: zero guadagno con i punti disponibili.
- **Più risoluzione di 720p**: già misurato, 1080p costa 22-65 ms contro 10-16.

### Raccomandazione

Cambiare la griglia da 13 a **21 punti × 12 campioni**, mantenendo il tempo totale. Criterio di
accettazione: RMSE su posizioni non usate sotto 1,8%, e la prova guidata conferma che il tempo
per parola non peggiora.

**Rischio dichiarato**: questa misura viene da una nonlinearità simulata. Se quella reale del tuo
occhio è diversa (o minore), il guadagno si riduce. La prova guidata con 21 punti lo dirà.

---

## 2. Interfaccia: cosa non funziona oggi

### Il difetto che sospetto sia il più grave

La barra di avanzamento è **dentro** il tasto, larga al massimo 200 pt, sotto due righe di testo.
Su un tasto da 450×196 pt (layout grande) la barra occupa un terzo della larghezza e sta in una
posizione che non è il centro dello sguardo. Quando fissi, la tua attenzione è al centro del
tasto; la barra è altrove.

Tre correzioni possibili, in ordine di costo:

1. **Anello attorno al tasto** che si chiude, invece di una barra interna. Il progresso diventa
   la forma del tasto stesso: nessun elemento da cercare. Costo: una `Shape` con `trim`.
2. **Riempimento dal basso** del tasto, come un contagocce. Sempre centrato, sempre grande.
3. **Solo il punto finale**: nessuna barra, il tasto cambia colore quando manca meno di 0,2 s.
   Meno informazione, zero distrazione.

Consiglio la 1: è l'unica che comunica "quanto manca" senza spostare l'attenzione dal centro.

### Cosa manca del tutto

| Cosa | Perché serve | Costo |
|---|---|---|
| **Cronometro per parola** visibile | oggi il tempo per parola esiste solo nei log | 1 h |
| **Indicatore "il prossimo tasto è pronto"** | dopo una selezione non si sa se lo sguardo è stato rilevato | 2 h |
| **Anteprima della parola che si sta componendo** | i gruppi pendenti sono una stringa `"abc · def"`, non la parola | 3 h |
| **Storico visibile delle ultime 3 scelte** | per capire cosa ha sbagliato senza tornare indietro | 2 h |

### Cosa toglierei

- Il badge `S1 RAPIDO / S2 PRECISO`: comunica un'architettura interna, non un beneficio. Nessun
  utente decide in base a quello.
- Il secondo cerchio piccolo dentro ogni tasto: ridondante con il bordo colorato.
- Le tre sottigliezze `SNAP 82%` / `Tasto N` / `0.58 s`: sono per me, non per l'utente. Vanno
  spostate nella diagnostica.

---

## 3. Feature: cosa vale costruire, in ordine

### 3.1 Composizione a due velocità (già abbozzata, da finire)

La tastiera a gruppi costa 4-7 fissazioni per lettera. Con 21 punti e 12 campioni la
calibrazione è più precisa, quindi il layout compatto diventa più affidabile: 9 tasti grandi
invece di 4+4+gruppo.

Misura da fare: fissazioni per parola nei due layout sulla stessa frase, prima e dopo la
calibrazione a 21 punti.

### 3.2 Dettatura come canale affiancato

Apple Speech, on-device, già disponibile. Non sostituisce lo sguardo: lo affianca. Un tasto
"Dettatura" che ascolta 5 secondi e mette il testo nella bozza, dove Correggi funziona già.

Perché vale: se la voce funziona, il costo per parola crolla. Se non funziona (afasia, tracheo,
ambiente rumoroso), non hai perso niente perché lo sguardo resta.

Costo: 1 giorno. Rischio: il permesso microfono e la privacy di un canale audio.

### 3.3 Blink come conferma rapida

I landmark danno già l'apertura palpebrale (la uso come 12ª feature). Un blink di 300 ms
sostenuto può valere "conferma" o "annulla" senza muovere lo sguardo.

Perché vale: elimina un viaggio verso il tasto Correggi nei casi frequenti.

Rischio misurato: la persona con tremore ha fatto 24 blink involontari in 5 minuti da affaticata.
Servirebbe una soglia adattata **per utente**, che è esattamente ciò che `PersonalModel` sa fare.

Costo: 2 giorni. Consiglio: dopo aver misurato i blink reali dalla prova guidata.

### 3.4 Correzione a due candidati

Dopo una parola sbagliata, invece di ripercorrere i gruppi: "intendevi *casa* o *cava*?" con due
tasti. Il lessico sa già quali parole erano plausibili.

Costo: mezza giornata. È la feature con il miglior rapporto valore/rischio dopo la calibrazione.

---

## 4. Cosa ho scartato e perché

| Idea | Motivo |
|---|---|
| Mesh 3D della profondità da camera singola | serve δz ≤ 12 mm; la depth monoculare dà 30 mm. Già verificato. |
| Compensare la latenza spostando il puntatore | misurato: sbaglia più spesso di quanto indovini |
| Snap più aggressivo | a 0,82 il puntatore non salta più; alzarlo riporta il problema |
| Sessioni multiple di calibrazione mediate | serve una media pesata con verifica, non più punti |
| Laya come tracker oculare | non lo è: è un modello di decisioni |
| Generazione di testo libero | un errore in un ausilio comunicativo non è correggibile dall'utente |

---

## Ordine proposto

1. **Calibrazione a 21 punti** (mezza giornata) — il guadagno misurato più grande
2. **Anello di progresso sul tasto** (2 h) — il difetto UX più probabile
3. **Correzione a due candidati** (mezza giornata)
4. **Ripulire la barra superiore** (1 h)
5. **Dettatura affiancata** (1 giorno) — solo dopo la prova guidata
6. **Blink** (2 giorni) — solo con i dati reali dei falsi positivi
---

## Verifica indipendente della ricerca sulla fusione dei segnali

Un subagente ha proposto dieci tecniche. Le ho verificate riproducendo i suoi banchi e
misurando sui dati reali del progetto. Tre proposte reggono, quattro sono da scartare, e due
contengono errori che avrebbero peggiorato il prodotto.

### Reggono

**1. Ancoraggio della deriva periodico.** Era la proposta numero 2, ed è quella con il
rapporto migliore. Il `DriftCheck` esisteva ma girava due volte per sessione. Misurato su un
random walk di bias, dieci minuti:

| deriva/step | nessun ancoraggio | ogni 5 s |
|---|---|---|
| 0,0005 | 0,0209 | **0,0167** |
| 0,0015 | **0,2229** | **0,0467** |
| 0,0040 | 0,4887 | **0,1090** |

A deriva moderata è un guadagno di cinque volte. **Implementato** in `DriftSchedule`: un tasto
"Verifica deriva" appare nel menu Sistema quando sono passati cinque secondi, mai mentre scrivi.

**2. Correzione a forza piena, non al 50%.** Il subagente proponeva di mediare la correzione.
Ho misurato entrambe contro "nessun ancoraggio", cosa che lui non aveva fatto:

| deriva/step | pieno | metà |
|---|---|---|
| 0,0005 | **0,0167** | 0,0328 |
| 0,0015 | **0,0467** | 0,2038 |
| 0,0040 | **0,1090** | 0,3533 |

Il blending non smorza il rumore: lascia metà della deriva e aspetta l'ancoraggio successivo per
dimezzarla ancora, cosa che non converge. **Corretto a gain 1,0**, con il motivo scritto nel
codice.

**3. Nessun cambiamento al filtro.** Il Kalman proposto come "guadagno massimo" (−90%) è
misurato su un banco che usa una deriva di 0,0007/step e un rumore di 0,010. Nel progetto il
rumore reale del soggetto 1 è 0,102 e del soggetto 2 è 0,257. Nella sua stessa tabella, a
0,257 il Kalman **perde** (0,2186 contro 0,2049 di one-euro). Il −90% vale solo in condizioni
migliori di quelle reali. **Non implementato**: il filtro attuale regge dove conta.

### Scartate, con il motivo

**OpenCV.** Il subagente l'ha compilata davvero: 182 MB di framework, binario da 52 KB a
14 MB, e **collisione di classe ObjC**: `KalmanFilter` esiste sia in OpenCV sia in
`CinematicFraming` di macOS, quindi warning a ogni avvio e rischio di cast sporadici. Il
guadagno misurato della fusione occhi+posa che OpenCV abiliterebbe è **0,7%** (0,1000 → 0,0993).
Costo 4-8 ore. **No.**

**Fusione binoculare a monte.** Questa è la correzione più importante. Il subagente riporta
−32/−43%. La teoria con la sua stessa formula dà −29% solo a correlazione zero. Ho misurato la
correlazione **reale** fra i due occhi su 1839 frame:

| Asse | Correlazione | Guadagno della media |
|---|---|---|
| X | **0,99** | **0,25%** |
| Y | 0,16 | 23,8% |

Sull'asse X (quello che conta di più) i due occhi sbagliano **insieme**, perché l'errore è la
posa della testa, non i landmark. Mediarli non guadagna nulla. E frame con un occhio corrotto:
**0 su 1839**. Il −43% del suo banco viene da blink iniettati al 5%, che nei dati reali non ci
sono.

Inoltre la regressione usa già le 4 colonne oculari con pesi appresi: misurato, la media a monte
cambia l'errore dello **0,03%**.

**Predizione a traiettoria.** Il subagente dice che peggiora, e ha ragione: 0,0140 → 0,1561 con
un frame di anticipo. Conferma la scelta già fatta di non compensare.

**Vision Pro, MediaPipe Iris, vergenza.** Nessuna API pubblica, guadagno solo su un soggetto,
errore double del pavimento. Coerenti con quanto già deciso.

### Cosa non ha misurato e andrebbe misurato

- Il Kalman con il rumore **reale** del soggetto 2 (0,257): la sua tabella suggerisce che perde,
  ma non ha provato a tarare q su quel livello.
- La fusione binoculare **dentro il fit** come pesi per asse: l'asse Y guadagnerebbe il 24% se
  gli si desse peso diverso dall'asse X. Idea da provare, non ancora fatta.

---

## Sfondo bianco in calibrazione, e due leve sull'errore

### Sfondo bianco: implementato, con il dubbio scritto accanto

Lo schermo è la superficie più grande nella stanza. Durante la calibrazione era scuro: riflette
poco e il volto è illuminato solo dall'ambiente, che è la condizione peggiore per i landmark.
Uno sfondo bianco a 55 cm aggiunge circa uno stop di luce sul volto.

**Il contro-effetto è il riflesso pupillare**: un campo luminoso restringe la pupilla, e una
pupilla da 2,5 mm ha meno bordo da localizzare di una da 6 mm. Il modello di questi due effetti
dice che il bianco vince sempre:

| Luminosità | Rumore sensore | Pupilla | Errore edge |
|---|---|---|---|
| 0,05 | 4,47 | 6,6 mm | 1,38 |
| 0,50 | 1,45 | 3,7 mm | 0,59 |
| 1,00 | 1,00 | 2,5 mm | **0,50** |

Ma le costanti sono stimate, non misurate sul tuo occhio. Per questo è un'impostazione
(`Calibra su sfondo bianco`, attiva) e non una scelta fissa: la prova guidata con e senza
dice quale conviene a te.

Testo e bersaglio si invertono sul bianco. Cyan su bianco è 1,5:1, illeggibile: il bersaglio
usa un anello scuro e il testo diventa nero.

**Non misurato**: ho tentato la cattura reale con la finestra bianca e la camera ha rilevato
zero volti in 60 frame — troppo buio o troppo lontano. Serve una prova con te davanti.

### Peso dei punti alla raccolta: +5% misurato

Un punto raccolto con l'occhio ancora in movimento ha uno spread largo, ma oggi pesa come uno
pulito. Il fit Huber lo riduce *dopo*; pesarlo *alla raccolta* costa niente di più.

Misurato con 15% dei punti raccolti male (rumore triplo e bias di 0,02), nonlinearità asin:

| | Errore |
|---|---|
| Senza pesi | 0,0080 |
| Con pesi | **0,0075** (−5%) |

Il peso è `1/(spread/riferimento)²`, limitato a un minimo di 0,25: un utente con tremore alto
non deve vedersi azzerati tutti i punti. Verificato: con pesi uniformi il risultato è
**identico** al fit senza pesi, quindi la modifica non tocca il caso pulito.

### Cosa NON ho fatto

- **Kalman**: perde al rumore reale del soggetto 2 (0,2186 contro 0,2049).
- **OpenCV**: 182 MB, collisione `KalmanFilter`, guadagno 0,7%.
- **Fusione binoculare**: lavora su una componente che vale il 7% dell'errore totale.
- **Predizione**: 11× peggio.

L'errore dominante non è negli occhi: è nella mappatura e nella deriva. Le due leve che ho
applicato (ancoraggio periodico, peso alla raccolta) colpiscono quella parte.
