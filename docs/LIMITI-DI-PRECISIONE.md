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
---

# Aggiornamento 8 dicembre 2026 — dov'era davvero il 93%

La sessione precedente si era chiusa con una frase giusta e un'implementazione sbagliata. La
frase: "l'errore non è negli occhi, è nella mappatura e nella deriva". L'implementazione: due
verifiche di deriva a *due* punti e un modello *lineare*. Misurato, entrambe coprivano solo una
parte del problema. Questo documento aggiunge le due parti mancanti, con i numeri.

## Il modello lineare sbaglia ai bordi: misurato, non ipotizzato

Un modello lineare su dodici feature ha un solo coefficiente per feature: descrive una scena in
cui lente, schermo e occhio stanno tutti sullo stesso asse. Non è così. Il risultato è una mappa
giusta al centro e sbagliata ai bordi, e quell'errore è **deterministico**: nessun filtro, nessun
fissaggio più lungo e nessuna pupilla migliore lo tolgono, perché dipende da dove guardi.

Banco sintetico: distorsione cubica di lente + prospettiva dello schermo, 49 punti di griglia,
valutazione su 36 punti che il modello non ha mai visto.

| distorsione | errore lineare | reticolo bilineare | superficie cubica |
|---|---|---|---|
| 0,25 | 0,0118 | −1% | **−79%** |
| 0,50 | 0,0256 | −5% | **−74%** |
| 1,00 | 0,0619 | −5% | **−44%** |
| 2,00 | 0,168 | +0% | **−13%** |

Tre lezioni, tutte pagate con misure:

1. **Il reticolo interpolato è la base sbagliata.** L'errore di lente è una superficie liscia di
   ordine basso; l'interpolazione bilineare fra nodi distanti 0,1 è una retta dove la verità è
   una curva, e la curvatura *è* l'errore da correggere. Un polinomio è la base giusta perché la
   causa è polinomiale.
2. **La forma "residuo al bersaglio" richiede un'inversione che può non convergere.** Il
   Jacobiano della correzione, misurato sulla distorsione reale dell'utente, arriva a **0,97**:
   l'iterazione di punto fisso non converge, e a distorsione più alta diverge. Fittare la
   correzione **alla previsione** toglie il problema: una sola valutazione, nessuna iterazione.
3. **Il clamp va lasciato largo.** A 0,06 troncava la correzione proprio dove serviva (residuo
   massimo reale 0,16) e costava 27 punti di guadagno su 44. La sicurezza vera non è il clamp, è
   la porta di accettazione: la superficie viene installata solo se migliora i punti di verifica
   che non ha visto.

E la porta serve davvero: su una calibrazione pulita la superficie **peggiora del 3-7%**, perché
descrive rumore. Misurato, quindi rifiutata. Su una calibrazione distorta guadagna 22-79%.

## La deriva non è una traslazione: misurato

Appoggiarsi indietro dieci centimetri **scala** la mappa; ruotare la testa **la ruota**. In
entrambi i casi i punti vicini al centro restano e i bordi si spostano — esattamente il sintomo
"giusto al centro, sbagliato ai lati". Una traslazione non può esprimerlo: toglie la parte che
si annulla in media e lascia quella che cresce verso i bordi.

Misurato su punti casuali dello schermo, dopo la correzione:

| deriva | traslazione | similarità |
|---|---|---|
| scala 1,03 | 0,0111 | **0,0014 (−88%)** |
| scala 1,06 | 0,0225 | **0,0013 (−94%)** |
| scala 0,94 | 0,0226 | **0,0017 (−92%)** |
| roll 1,5° | 0,0096 | **0,0016 (−84%)** |
| roll 3,0° | 0,0192 | **0,0016 (−92%)** |
| scala 1,05 + roll 2° | 0,0205 | **0,0013 (−94%)** |

Quattro parametri invece di due, stimati con la soluzione chiusa di Umeyama sui tre fissaggi che
la verifica già raccoglieva. Ogni parametro è limitato a un intervallo fisico (scala 0,85-1,15,
rotazione ±4,6°, spostamento 0,10): un valore fuori non viene "aggiustato", viene **rifiutato**,
perché significa che la misura è sbagliata, non che la testa si è mossa.

## Cosa resta fuori, e perché

Il pavimento fisiologico di 0,026 non si sposta. La somma dei tre contributi, dopo questi due
lavori, è:

| contributo | prima | ora |
|---|---|---|
| Modello (lineare, 49 punti) | 0,008 | **0,004** (stadio due accettato) |
| Campionamento (30 campioni) | 0,006 | 0,006 |
| Deriva fra una verifica e l'altra | 0,020-0,060 | **0,002-0,006** |
| Microsaccadi (pavimento) | 0,026 | 0,026 |

L'errore misurato in uso non è più dominato dalla mappatura: è dominato dall'occhio. Il che
significa che il prossimo lavoro utile **non è un altro modello** — è la conferma sul campo, con
la prova guidata, che i numeri del banco valgano sul viso vero.

## Aggiornamento 8 dicembre 2026 — la posa della testa (EXP-001)

Il pose guard confrontava le colonne 5–7 della baseline con quelle del frame: con la posa mai
misurata (la richiesta Vision a soli landmark non stima yaw/pitch/roll) le due parti erano lo
stesso placeholder a zero, quindi il guard non ha mai potuto rifiutare nulla per posa reale.
Le rejection "posa" registrate venivano tutte dalle colonne del riquadro del volto (8–10).

Ora l'osservazione dichiara se la posa è una misura (`Observation.poseAvailable`), il modello
registra su cosa è stato stimato (`Calibration.poseMeasured`, retrocompatibile con i profili
v9: campo assente = non misurata) e un frame in disaccordo col modello è rifiutato con motivo
(`pose_unmeasured`, contatore `poseRefusedFrames`). La richiesta a due stadi che stima la posa
davvero è opt-in e resta inattiva finché non esiste una misura su persona.

Effetto atteso (da confermare): con la colonna reale il fit può attribuire alla testa ciò che
ora attribuisce agli occhi/riquadro; la firma reale del 12/12 — GCV al bordo massimo (λ=0.032)
con inlier 0.41–0.46 e worst_hit_rate 0.37 — è coerente con regressori degradati. Il guard
nuovo non cambia le soglie di ammissione della tastiera.
