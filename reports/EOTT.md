# Prima prova su webcam registrata con bersagli

Due segmenti dello stesso partecipante del dataset Eye Of The Typer di Brown University sono stati usati per un confronto esplorativo: il Dot Test iniziale per il fit e il Final Dot Test per la verifica. Il benchmark pubblicato comprende 51 partecipanti, mentre questa prova riguarda **un partecipante, P_01**. Il bersaglio è la posizione del punto mostrato, non una conferma che il partecipante guardasse esattamente quella coordinata. Le nove posizioni ricompaiono nella seconda registrazione, quindi la misura è temporale su punti ripetuti. [Dataset e protocollo](https://webgazer.cs.brown.edu/data/) · [Articolo degli autori](https://jeffhuang.com/papers/EyeTyper_ETRA18.pdf)

## Risultato misurato

| Allineamento (variazione temporale) | RMSE occhi e posa | RMSE soli occhi | RMSE sola posa | Errore massimo combinato |
|---|---:|---:|---:|---:|
| −0,2 s | 0,3584 | 0,3587 | 0,5272 | 0,4619 |
| Da eventi di registrazione | 0,3609 | 0,3611 | 0,5273 | 0,4718 |
| +0,2 s | 0,3863 | 0,3859 | 0,5275 | 0,4849 |

Unità: coordinate del viewport normalizzate per asse. Non equivalgono a gradi visivi. La verifica del segnale oculare è risultata insufficiente per tutti gli allineamenti con la configurazione corrente. L'elaborazione Vision nel replay aveva una mediana intorno a 6 ms per frame e non includeva latenza della webcam, del display o della selezione.

A titolo esplorativo, sullo stesso allineamento centrale si è confrontata una regolarizzazione più debole. Il valore combinato è sceso da 0,3609 a 0,2447 con penalità 0,0002, ancora oltre la soglia attuale del layout a quattro regioni. Riducendo ancora la penalità, l'errore è salito a 0,5603. La scansione condivide lo stesso insieme di verifica: può suggerire ipotesi, ma non stabilisce un'impostazione generale e non cambia i parametri della build. Il primo risultato giustifica un confronto con landmark dell'iride più espliciti e una calibrazione valutata su più persone.

## Riproduzione

Dall'archivio pubblico EOTT, in `WebGazerETRA2018Dataset_Release20180420/P_01/`, estrarre i due file video. L'archivio completo supera i 21 GB e il server consente di prelevare singoli membri tramite richieste HTTP Range. I video e gli altri dati dei partecipanti non sono inclusi negli output.

| Fase | File WebM | SHA-256 |
|---|---|---|
| Fit | `1491423217564_3_-study-dot_test.webm` | `5c13b1a96dfd244d7daf636b6caf4040864a5120fb58abd113b678fa99d60654` |
| Verifica | `1491423217564_35_-study-dot_test_final.webm` | `938a3c93b50b6944639332671f9698ec9dff1928de7e10d10cd53fd1033ee719` |

Ricodificare ciascun WebM senza audio con `ffmpeg -i input.webm -an -c:v libx264 -pix_fmt yuv420p -fps_mode passthrough output.mp4`, mantenendo ordine iniziale, finale. Concatenare i due MP4 tramite il demuxer concat di FFmpeg con `-c copy`. Nella prova, la durata complessiva era 61,4 s. Il JSON allegato usa il viewport 1440 × 679, l'epoca di inizio dei due video e l'offset del secondo segmento risultante dalla concatenazione. Per il fit, si è preso l'intervallo da 0,98 a 0,13 secondi prima dell'ultimo click entro 14 px dal punto. Per la verifica, si è preso il tratto da 0,75 s dopo l'inizio a 0,40 s prima della fine di ciascun bersaglio del TSV, tagliando le code al termine del video. L'allineamento al primo fotogramma è approssimativo.

```sh
swift run -c release gaze-replay joined.mp4 reports/eott-p01-fixations.json --compare-ridge
```

Per la sensibilità si spostano gli intervalli di ±0,2 s, sempre entro la durata dei segmenti. La prova non include l'esito in una sessione con Sguardo, il dwell, parole/minuto, correzioni o inserimento nelle altre app.
