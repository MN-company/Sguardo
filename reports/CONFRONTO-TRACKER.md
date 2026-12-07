# Vision e MediaPipe su due partecipanti EOTT

Il confronto usa i Dot Test iniziale e finale di P_01 e P_02 per calibrazione e verifica. I nove bersagli ricompaiono nel filmato finale. L'allineamento è basato su eventi e finestre temporali approssimate. L'errore è RMSE euclideo in coordinate normalizzate del viewport e misura la distanza dal bersaglio mostrato. Il campione ha due partecipanti e non misura la digitazione. [Dataset EOTT](https://webgazer.cs.brown.edu/data/)

## Risultati

| Modello e penalità | P_01 RMSE | P_02 RMSE |
|---|---:|---:|
| Vision, occhi + posa, 0,02 (app attuale) | 0,3609 | 0,3870 |
| MediaPipe, iridi + posa, 0,02 | 0,3662 | 0,3551 |
| Vision, soli occhi, 0,0002 | 0,2105 | 0,7588 |
| MediaPipe, sole iridi, 0,0002 | 0,2355 | 0,1537 |
| MediaPipe, iridi + posa, 0,0002 | 0,9983 | 0,5609 |

La variante MediaPipe con sole iridi e penalità 0,0002 è promettente per P_02. Il punto peggiore distava 0,2491 su P_02 e 0,3096 su P_01. P_01 rimane sopra la soglia d'errore medio e di punto peggiore prevista per il layout a quattro regioni. Le varianti con penalità ridotta sono esplorative: sono confrontate sugli stessi dati di verifica e non costituiscono una scelta di configurazione. Il confronto non assegna un vincitore generale. Aggiungere la posa con una penalità troppo bassa può peggiorare molto la previsione su una ripresa successiva.

Vision ha richiesto una mediana di circa 6,5–6,6 ms per fotogramma, contro circa 8,4–8,6 ms per MediaPipe CPU. Vision misura chiamata e estrazione delle feature. MediaPipe misura chiamata e calcolo delle feature NumPy, escludendo decodifica e conversione BGR→RGB. I tempi riguardano il replay offline e non misurano il ritardo percepito dall'utente.

## Riproduzione

Preparare i video secondo `EOTT.md`. Anche P_02 si trova nell'archivio EOTT, con `1491487691210_3_-study-dot_test.webm` (SHA-256 `8edab1217a7a8231660a4071a400bd1090dfed9ca090a2c2120aa091fd1114b8`) e `1491487691210_27_-study-dot_test_final.webm` (SHA-256 `445337ddbc5021300a95aa47cca79f42edf6be9b98f13e9b8973e204c7ee9737`). I JSON allegati derivano dalle finestre dei click iniziali e dai nove intervalli finali. Su P_02 la coda dell'ultimo intervallo è stata tagliata a 0,4 s prima della fine dichiarata della registrazione. I filmati originali e i log di interazione restano fuori dal pacchetto.

Il primo tentativo a frequenza variabile ha prodotto conteggi diversi con AVFoundation e OpenCV. Per il confronto finale, convertire il video concatenato in un flusso a 30 FPS con `ffmpeg -i joined.mp4 -an -vf fps=30 -c:v libx264 -pix_fmt yuv420p -bf 0 joined-cfr.mp4`. La conversione può duplicare o scartare frame, ma fornisce la stessa sequenza temporale alle due pipeline. I conteggi per gli intervalli annotati sono 707 per P_01 e 703 per P_02 per entrambi i programmi. Consultare i quattro log allegati per i campioni validi per intervallo.

Per MediaPipe creare un ambiente Python arm64 separato e installare `scripts/bench/requirements.txt`. Usare il [modello Face Landmarker float16/1](https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task), SHA-256 `64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff`. La pipeline usa la modalità video CPU, i centri delle iridi rispetto agli angoli degli occhi e un filtro per apertura e posa. OpenCV decodifica e converte i fotogrammi. [API MediaPipe Face Landmarker](https://developers.google.com/edge/mediapipe/solutions/vision/face_landmarker)

```sh
swift run -c release gaze-replay joined-cfr.mp4 reports/eott-p01-fixations.json --compare-ridge
python scripts/bench/iris_replay.py joined-cfr.mp4 reports/eott-p01-fixations.json face_landmarker.task
```

La build macOS rimane su Vision. La libreria MediaPipe del pacchetto Python è arm64 ed espone funzioni C del Face Landmarker. Integrare quel percorso richiederebbe gestione delle risorse e della licenza, oltre a una nuova validazione. Questi primi risultati suggeriscono di verificare le feature oculari e la scelta della regolarizzazione su più persone prima di aggiungere il runtime all'app.

## Sensibilità alla penalità della posa

Replay a 30 FPS con `gaze-replay --compare-pose-ridge`, stessi intervalli per tutti i valori di ogni riga. RMSE in coordinate normalizzate.

| Registrazione e tracker | RMSE con 0,05 | Minimo RMSE tra i quattro valori | Verifica contributo degli occhi |
|---|---:|---:|---|
| P01 Vision | 0,1167 | 0,1164 con 0,10 | Superata sempre |
| P02 Vision | 0,4331 | 0,4282 con 0,025 | Fallita sempre |
| P02 MediaPipe | 0,1739 | 0,1730 con 0,10 | Superata sempre |

Su P01 Vision il minimo RMSE ha un errore massimo leggermente maggiore del valore di serie (0,1934 contro 0,1929). Su P02 la scelta del tracker influisce più del valore di penalità provato. Questi risultati misurano i centri delle fissazioni del dataset e lasciano da misurare oscillazione, velocità e attivazioni con la webcam del Mac. La build mantiene 0,05.

Output: [P01 Vision](p01-pose-ridge.txt), [P02 Vision](p02-pose-ridge.txt), [P02 MediaPipe](p02-mediapipe-pose-ridge.txt).

## Oscillazione nelle fissazioni di P02

Il replay applica il filtro Swift ai timestamp dei campioni validi, ripartendo a ogni fissazione. La dispersione RMS misura la distanza dal centro della singola fissazione in coordinate normalizzate. Il massimo tra le nove fissazioni scende da 0,3627 a 0,2644 per Vision e da 0,2736 a 0,1718 per MediaPipe. I replay sono stati eseguiti in parallelo e i loro tempi di elaborazione non vengono usati per confrontare la latenza. La prova non include transizioni tra tasti.

[Vision](p02-vision-stability.txt) · [MediaPipe](p02-mediapipe-stability.txt)

## Regolazione della reattività del filtro

`gaze-replay --compare-filter` confronta la peggiore dispersione di fissazione del video. La transizione usa invece uno spostamento sintetico di metà larghezza, con rumore alternato a 30 FPS. Il tempo indica quando il punto filtrato entra entro 0,04 dal bersaglio.

| Configurazione | Dispersione a 0,35 Hz | A 0,55 Hz (serie) | A 0,75 Hz |
|---|---:|---:|---:|
| P01 Vision | 0,0821 | 0,0855 | 0,0867 |
| P02 Vision | 0,2625 | 0,2644 | 0,2646 |
| P02 MediaPipe | 0,1713 | 0,1718 | 0,1715 |
| Tempo sintetico al bersaglio | 267 ms | 233 ms | 200 ms |

Il passaggio a 0,75 Hz guadagna un fotogramma nello scenario sintetico. Le dispersioni osservate cambiano poco, con direzione diversa tra i tracker su P02. La taratura resta una variante da confrontare dal vivo. Il valore di serie resta a 0,55 Hz.

[P01 Vision](p01-vision-filter-sweep.txt) · [P02 Vision](p02-vision-filter-sweep.txt) · [P02 MediaPipe](p02-mediapipe-filter-sweep.txt)
