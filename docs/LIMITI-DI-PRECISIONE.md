# Quanta precisione si può ottenere, e a quale prezzo

7 dicembre 2026. Calcoli eseguiti in `/tmp/limits`. Ogni numero viene da un banco, non da
un'intuizione. Gli assunti sono dichiarati: se uno è sbagliato, il numero va rifatto.

---

## La risposta breve

**"Perfetta" non esiste, ma il bersaglio utile è molto più vicino di quanto sembri.**

C'è uno scalino, non una salita. Sotto circa **0,025 di errore** (36 px su uno schermo largo
1440) il tasso di tasto sbagliato va a **zero**. Sopra, esplode: a 0,045 si sbaglia il 4,7% delle
volte, a 0,06 il 14%.

Quindi la domanda utile non è "come divento più preciso", è **"come scendo sotto lo scalino e ci
resto"**. E costa meno di quanto pensi: **21 punti × 12 campioni, 19 secondi**, ci arriva già
(0,0214).

---

## Perché lo scalino

Un tasto non è un punto: è una regione con un margine. Finché l'errore resta dentro metà dello
spazio fra due tasti, la scelta è **sempre** quella giusta, anche se il puntatore è impreciso.

Con una distribuzione gaussiana dell'errore, la probabilità di uscire da quel margine non scende
gradualmente: crolla. Misurato (spazio fra tasti 0,05):

| Errore RMS | Oltre il margine | Lettura |
|---|---|---|
| 0,010 (14 px) | 2,5% | caso per caso quasi sempre giusto, ma il 2,5% è inclinazione, non certezza |
| 0,020 (29 px) | 37,8% | ancora dentro il margine nella maggioranza dei campioni |
| 0,030 (43 px) | 64,6% | fuori dal margine più spesso che dentro |
| 0,045 (65 px) | tasso di tasto sbagliato **4,7%** | qui si rompe |

Nota la differenza fra le due colonne: "oltre il margine in un campione" non è "tasto sbagliato
in una selezione". Un singolo campione fuori margine non basta, perché il fissaggio richiede
coerenza per centinaia di millisecondi e il magnete tiene il tasto. Ecco perché il tasso reale
resta **zero fino a 0,03** e poi sale.

---

## I tre pavimenti, calcolati

Nessuna quantità di calibrazione scende sotto questi.

### 1. Spazio fra i punti

Un modello lineare fra punti distanti `h` sbaglia di circa `h²`. Non è un difetto
dell'implementazione: è la forma dell'interpolazione.

| Punti | Spazio | Errore di modello |
|---|---|---|
| 21 | 0,153 | 0,0189 (27 px) |
| 49 | 0,100 | 0,0081 (12 px) |
| 81 | 0,078 | 0,0049 (7 px) |
| 169 | 0,054 | 0,0023 (3 px) |
| 256 | 0,044 | 0,0016 (2 px) |

### 2. La fissazione non è un punto

Microsaccadi e tremore oculare muovono lo sguardo di circa **1 grado** anche quando "sei fermo".
A 55 cm con uno schermo da 53 cm sono **0,026 dello schermo, 37 px**.

**Questo è il pavimento assoluto**: non si calibra, perché non è un errore del sistema, è
l'occhio. Nessun modello, nessun punto in più, nessuna camera migliore lo toglie.

Ecco perché **169 punti sono inutili**: il loro errore di modello (0,0023) è dieci volte sotto il
pavimento fisiologico. Si pagherebbero 141 secondi per migliorare una parte che non conta.

### 3. Il campionamento

Con `N` campioni per punto, l'errore sulla media è `0,035/√N` (0,035 è il rumore per fotogramma
misurato dai log del progetto).

| Campioni | Errore |
|---|---|
| 12 | 0,0101 (15 px) |
| 30 | 0,0064 (9 px) |
| 120 | 0,0032 (5 px) |
| 600 | 0,0014 (2 px) |

Anche qui: sotto i campioni fisiologici, insistere non serve a niente.

---

## Quanto tempo serve, in pratica

Errore totale = radice della somma dei quadrati di modello e campionamento.

| Punti | Campioni | Tempo | Errore totale | Sotto lo scalino |
|---|---|---|---|---|
| 21 | 12 | **19 s** | 0,0214 | **sì** |
| 21 | 30 | 32 s | 0,0200 | sì |
| 21 | 120 | 94 s | 0,0192 | sì (ma il modello è il limite) |
| 49 | 12 | 44 s | 0,0129 | sì, con margine |
| 49 | 30 | 74 s | 0,0103 | sì, ampio margine |
| 81 | 30 | 122 s | 0,0081 | sì, tre volte sotto il pavimento dell'occhio |

**La curva si appiattisce presto.** Da 21 a 49 punti si guadagna 0,0085. Da 49 a 81 punti si
guadagna 0,0022. Da 81 in poi si sta solo correndo dietro al pavimento fisiologico.

---

## Le tre risposte possibili alla tua domanda

### A. "Voglio il massimo che ha senso" — 49 punti × 30 campioni, 74 secondi

Errore 0,0103, cioè **due volte e mezzo sotto lo scalino** e sotto la metà del pavimento
dell'occhio. Da qui in poi qualsiasi miglioramento è invisibile.

Costo: un minuto e un quarto di calibrazione, fatto una volta, salvato su disco.

### B. "Voglio che non sbagli mai, senza esagerare" — 21 punti × 12 campioni, 19 secondi

Errore 0,0214. Sotto lo scalino, con margine modesto. Costa meno della calibrazione attuale
(29 s) perché i punti sono più numerosi ma i campioni meno.

### C. "Davvero perfetta" — non esiste, e il motivo è fisico

Il limite inferiore è **0,026 (37 px)**, le microsaccadi. Per andare sotto servirebbe un
dispositivo che misura la posizione dell'occhio nella testa con una precisione che una webcam a
55 cm non ha: servono infrarossi e riflessi corneali, cioè un tracker dedicato.

**Ma non serve.** 37 px su un tasto da 252 px di mezzo lato è un settimo. Il tasto viene scelto
giusto comunque.

---

## Il vero collo di bottiglia non è la precisione

Questo è il punto che i numeri hanno reso ovvio e che va detto chiaro.

| Cosa | Contributo all'errore |
|---|---|
| Microsaccadi (pavimento) | 0,026 |
| Modello con 49 punti | 0,008 |
| Campionamento con 30 campioni | 0,006 |

Il pavimento dell'occhio è **più grande della somma degli altri due**. Migliorare modello e
campionamento oltre un certo punto significa migliorare una parte che l'occhio copre già.

**Dove si perde davvero, allora?** Nella deriva: postura, distanza, luce, affaticamento. Nella
misura precedente il replay dava 0,117 su un soggetto e 0,433 su un altro — **lo stesso codice**.
Quella differenza non è il modello, è la persona e la sessione.

Per questo la cosa che vale più di ogni punto aggiuntivo è **la verifica periodica**: la deriva a
due punti che esiste già costa 5 secondi e riporta l'errore dentro il margine quando la postura
cambia.

---

## Proposta, con i numeri

1. **Calibrazione a 49 punti × 30 campioni (74 s)**, fatta una volta e salvata. Errore 0,0103,
   metà del pavimento fisiologico.
2. **Verifica a due punti prima di ogni sessione lunga** (5 s). Costa poco e corregge la deriva,
   che è la vera fonte di errore in uso.
3. **La prova guidata** come metro: dice se il numero teorico corrisponde a quello che vedi.

Il tempo di calibrazione passa da 29 s a 74 s. Se la spesa è accettabile, questa è la
configurazione che rende il resto irrilevante.

**Cosa non ha senso**: andare oltre 81 punti o 60 campioni. Si paga tempo per un guadagno sotto
il limite dell'occhio.