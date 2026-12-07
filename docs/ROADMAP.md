# Roadmap operativa Sguardo

Aggiornata al 7 dicembre 2026. Ogni fase ha un criterio di accettazione **misurabile**: senza
quello, non è finita. Le fasi esplorative producono una decisione scritta, non codice.

## Bussola

Tre numeri decidono se un'idea vale il lavoro:

1. **Secondi per parola** — obiettivo < 9 s in layout compatto.
2. **Selezioni sbagliate per 100** — obiettivo 0.
3. **Minuti prima che la stanchezza degradi la precisione** — obiettivo > 20.

## Cosa è già fatto (misurato, non stimato)

| Area | Stato |
|---|---|
| Filtro anti-tremore | mediana-5 + one-euro; 77% del jitter rimosso, latenza 6 frame |
| Snap magnetico | isteresi per tasto, geometria non indice, 0 flips su 400 frame al bordo |
| Rilascio | spostamento invece di viaggio in alto; soglia adattata al tremore |
| Calibrazione | 13 punti regolari + fit robusto GCV; RMSE 1,39% → 0,85% su posizioni non viste |
| Risoluzione | 720p (Vision 10-16 ms); 1080p misurato a 22-65 ms, scartato |
| Diagnosi movimento | misura il ritardo (80 ms → 80 ms misurati) che i punti statici non vedono |
| Readiness | stato esplicito; una calibrazione non verificata non può selezionare |
| Accessibilità | tasti focalizzabili, bordi 3,1:1, Esc esce dalla calibrazione |
| Distribuzione | entitlement camera, MediaPipe nel bundle, versione, build number |

Audit P0 chiusi (handoff Codex): confidenza autoreferenziale dello snap, annullamento che
eludeva la verifica, crop derivato da rapporti invece che da coordinate.

## Il principio che governa il resto

L'app deve **migliorare senza assistenza e senza mentire**. Due regole non negoziabili:

1. **Self-healing non significa auto-inganno.** Un sistema che si "aggiusta" può aggiustarsi
   verso il risultato sbagliato e sembrare sano. Ogni correzione automatica deve essere
   (a) reversibile, (b) misurata su dati non usati per sceglierla, (c) dichiarata all'utente.
2. **Continuous learning senza dataset segreto.** Tutto ciò che l'app impara resta sul Mac,
   è esportabile, cancellabile, e non contiene immagini né testo composto.

---

## Fase 7 — Self-healing dell'algoritmo (2 settimane)

Un solo obiettivo: **il sistema si accorge di essere degradato e torna sano da solo**, senza
che l'utente debba capire cosa è successo.

### 7.1 Sensori di salute (3 giorni)

- [ ] `HealthMonitor` con quattro sonde indipendenti: latenza frame, disponibilità volto,
      dispersione a riposo, accordo geometria/probabilità.
- [ ] Ogni sonda produce un punteggio 0-1 su finestra di 60 s, con la stessa logica di
      `SessionQuality` (mediana, non media: un singolo frame cattivo non deve allarmare).
- [ ] Un guasto è dichiarato solo se **due sonde** concordano. Una sola sonda che si muove è
      rumore; è la regola che evita di ricalibrare per un colpo di tosse.

**Accettazione:** su un banco sintetico con guasti iniettati (webcam spenta, volto perso,
deriva di 5%, rumore triplo) il monitor nomina il guasto giusto in ≥ 90% dei casi e non
segnala nulla su 10 minuti sani.

### 7.2 Azioni di riparazione, in scala (4 giorni)

Ordine di intervento, dal meno invasivo:

| Livello | Azione | Costo utente |
|---|---|---|
| L0 | Ricarica impostazioni sane, resetta disallineamenti interni | 0 |
| L1 | Ricalcola lo snap e l'isteresi dal tremore misurato | 0 |
| L2 | Verifica deriva a due punti | 5 s |
| L3 | Ricalibrazione completa **tra una parola e l'altra** | 40 s |
| L4 | Riprova webcam / chiedi di liberare la camera | 10 s |
| L5 | Modalità degradata dichiarata: tasti grandi, fissaggi lunghi | 0 |

- [ ] Escalation automatica con isteresi: si sale un livello, si aspetta 30 s, si misura.
      Mai due livelli nello stesso minuto.
- [ ] Ogni azione scrive `repair_started` / `repair_outcome` nel log con il motivo.
- [ ] L'utente vede **una riga**: "Segnale disturbato, ho allargato i tasti". Non un report.

**Accettazione:** partendo da una calibrazione degradata del 40%, il sistema torna sotto il
15% di errore entro 60 s senza input dell'utente, e **non** peggiora una sessione sana.

### 7.3 Le tre trappole da evitare (1 giorno)

- [ ] **Anti-oscillazione:** due azioni contrapposte non possono alternarsi. Contatore per
      livello; dopo due tentativi falliti si sale, non si ritenta.
- [ ] **Anti-mascheramento:** se la riparazione non riduce il punteggio misurato, viene
      annullata e il livello originale ripristinato. Una "riparazione" che non migliora è un
      bug, non un miglioramento.
- [ ] **Pavimento di qualità:** se dopo L3 la qualità è ancora insufficiente, l'app **dice**
      che il problema è hardware/illuminazione e smette di riprovare. Insistere è peggio che
      ammettere.

**Accettazione:** simulando un guasto irreparabile (webcam a 5 fps) il sistema si ferma a L5
dopo ≤ 3 tentativi e lo dichiara, senza loop.

### 7.4 Test del self-healing (2 giorni)

- [ ] Banco con guasti iniettati e checklist: 12 guasti, ognuno con esito atteso.
- [ ] Test "sessione sana invariata": 20 minuti, zero riparazioni.

---

## Fase 8 — Continuous learning locale (3 settimane)

L'app impara dalla persona senza mai mandare dati fuori, e senza peggiorare nel tempo.

### 8.1 Cosa si può imparare (e cosa no)

| Segnale | Si può imparare | Vincolo |
|---|---|---|
| Tremore tipico dell'utente | sì | soglie personali di `SessionQuality` |
| Tempo di fissazione preferito | sì | adattamento continuo, limitato a ±45% |
| Parole frequenti | sì | lessico locale, esportabile |
| Errori sistematici (bias) | sì | correzione di traslazione, già esistente |
| **Immagine del volto** | **no** | nessun frame su disco, mai |
| **Testo composto** | **no** | escluso dal log per progetto |

- [ ] `PersonalModel`: struttura versionata con (soglie, bias di deriva, pesi lessico),
      scritta solo in `~/Library/Application Support/Sguardo`, JSON leggibile.
- [ ] Nessun frame, nessun landmark grezzo, nessun testo: solo scalari aggregati.

**Accettazione:** ispezione del file: contiene solo numeri e parole del lessico, nessuna
sequenza di coordinate.

### 8.2 Apprendimento con verifica (1 settimana)

Il problema del continuous learning è che può **deriva** verso il peggio e sembrare migliore,
perché si misura su ciò che ha già visto.

- [ ] Ogni proposta di aggiornamento si valuta su dati **non usati per produrla**: le
      selezioni delle ultime 24 h, divise in fit/validazione.
- [ ] Un aggiornamento si applica solo se migliora la validazione di ≥ 5% e non peggiora
      nessuna metrica oltre il 2%.
- [ ] Ogni aggiornamento è **reversibile con un pulsante** e conserva la versione precedente.
- [ ] Limite di deriva: il modello non può allontanarsi più del 25% dai valori di
      calibrazione in una singola sessione. Oltre, chiede una verifica.

**Accettazione:** su una serie sintetica di 10 sessioni con utente stabile, il modello migliora
il tempo per parola in ≥ 6 sessioni su 10 e non peggiora mai oltre il 2%. Con un utente che
cambia posizione, chiede verifica invece di adattarsi in silenzio.

### 8.3 Dimenticare (2 giorni)

- [ ] "Dimentica tutto": cancella `PersonalModel`, lessico appreso, profili. Conferma esplicita.
- [ ] Decadimento: i pesi non usati da 30 giorni tornano verso i valori di calibrazione.
      Un modello che ricorda troppo invecchia.

**Accettazione:** dopo "Dimentica tutto" il comportamento torna identico a un'installazione
nuova, verificato confrontando le metriche.

### 8.4 Il System One vero (1 settimana)

Oggi `SystemOneDecisionModel` ha pesi addestrati su etichette che ha scritto lui stesso: il
bench usa le stesse soglie di `CalibrationQuality`, quindi misura la propria regola. Non è
disonesto, ma non impara nulla.

- [ ] Sostituire i pesi fissi con la `Laya` (Apache 2.0, CoreML, ~5 ms su ANE): domande
      tipizzate — "questo fissaggio è affidabile?", "conviene una verifica?" — con probabilità
      calibrate.
- [ ] Laya **ordina**, non decide da sola: la decisione resta soglia esplicita e ispezionabile.
- [ ] Se Laya non è disponibile (modello non scaricato, dispositivo non idoneo), si torna ai
      pesi attuali senza errore.

**Accettazione:** il modello proposto su 200 fissaggi reali ha Brier score migliore del
modello a soglie fisse, e la decisione finale è riproducibile dalle probabilità salvate.

---

## Fase 9 — Ingresso ridondante (2 settimane)

- [ ] Blink come conferma/annulla, soglia adattata all'utente (i landmark danno già apertura
      palpebrale).
- [ ] Puntatore di testa come fallback quando gli occhi sono affaticati.
- [ ] Dettatura locale (Apple Speech, on-device) come canale di testo affiancato.
- [ ] Scansione a pulsante singolo: stessa macchina a riquadri, un solo evento di input.

**Accettazione:** completare "ho sete, per favore" con ciascun canale da solo, e con un canale
guasto senza rimanere bloccati.

---

## Fase 10 — Prodotto distribuibile (1 settimana, in parallelo)

- [ ] Notarizzazione con Developer ID, `notarytool`, `stapler`.
- [ ] `PrivacyInfo.xcprivacy` con le dichiarazioni reali (UserDefaults, timestamp, disco).
- [ ] Universal binary (arm64 + x86_64).
- [ ] Sparkle con feed firmato e canale stabile/beta.
- [ ] Crash report opt-in, con "copia diagnostica" a un clic.

**Accettazione:** installa da DMG senza avvisi, primo avvio spiega i permessi senza rimandare
a una guida esterna.

---

## Ordine e dipendenze

```
Fase 7 (self-healing) ──► Fase 8 (learning) ──► Fase 9 (ridondanza)
                                      └──────► Fase 10 (distribuzione, in parallelo)
```

La 7 viene prima della 8 perché il learning ha bisogno di sapere quando il segnale è sano: non
si impara da una sessione degradata.

## Cosa NON fare

- **Non inseguire i 60 fps.** Vision costa 4-7 ms a 640, 10-16 a 720, 22-65 a 1080. Il tetto
  è la precisione, non la frequenza.
- **Non aggiungere punti di calibrazione oltre 13.** Il guadagno è 0,15% per 26 s in più.
- **Non compensare la latenza spostando il puntatore.** Misurato: sbaglia più spesso di quanto
  indovini.
- **Non generare testo libero.** Un errore dell'LLM in un ausilio comunicativo non è
  correggibile dall'utente.
- **Non spostare il bundle.** Il percorso fisso è ciò che fa sopravvivere i permessi.
- **Non imparare dalle sessioni degradate.** Il learning ha bisogno di un gate di salute.
