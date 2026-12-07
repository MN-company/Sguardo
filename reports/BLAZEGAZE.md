# BlazeGaze offline

Upstream WebEyeTrack commit `75fbd2f5f784f2eb3a39675a8dcbf1b01c697f1c`. EOTT P_01/P_02, file e annotazioni come in `CONFRONTO-TRACKER.md`. Previsione preaddestrata, personalizzazione affine sui bersagli iniziali, misura separata sulla sessione finale. Filtro Kalman disattivato. Non è una replica del few-shot training dell'articolo.

Su P_01 con soglia di apertura oculare upstream 0,20, tre intervalli della riga inferiore avevano zero campioni validi. Il benchmark ha quindi rifiutato il calcolo dell'accuratezza. La soglia nativa dell'app resta invariata.

Riproduzione su Apple Silicon con Python 3.11, TensorFlow 2.22, MediaPipe 1.3 e OpenCV 5.1. Applicare `scripts/bench/webeyetrack-python311.patch` al commit indicato. Export `PYTHONPATH` verso la cartella `python` del checkout upstream, poi:

```sh
python scripts/bench/blazegaze_replay.py joined-cfr.mp4 reports/eott-p01-fixations.json
```

[Modello e implementazione WebEyeTrack](https://github.com/RedForestAI/WebEyeTrack)

## Soglia alternativa

P_02 con campionamento di un frame su tre e soglia di apertura 0,12: RMSE 0,1431, errore massimo 0,2247, oscillazione RMS peggiore 0,3029. Tempo mediano 132,2 ms, p95 285,6 ms sul percorso Python. L'errore dei centri delle fissazioni è promettente, ma l'oscillazione e la latenza rendono inadatto questo percorso al puntatore live. Soglia e runtime dell'app invariati.

P_01, stesso campionamento e soglia, dopo rigenerazione del video: RMSE 0,1680, massimo 0,2593, massima oscillazione RMS 0,1013, latenza mediana 30,0 ms e p95 32,9 ms. Le due sessioni differiscono molto per latenza e oscillazione. Il campione è troppo piccolo per generalizzare e la misura Python non equivale a una futura implementazione Core ML.

## Conversione Core ML

`scripts/bench/blazegaze_coreml.py PESI.keras OUTPUT.mlpackage` converte il grafo TensorFlow FP32. Pesi upstream SHA-256 `5b011cfe82466896e27b1ac3e18130117cafbc02dbc964a1ad7315f62005cc05`. Su un input sintetico, differenza massima 0,00000060. Su 100 chiamate dopo riscaldamento, mediana 7,75 ms TensorFlow e 2,63 ms Core ML (p95 8,44 e 4,51 ms). Pacchetto 724 KiB. La misura riguarda solo la rete e include l'invocazione Python. Ritaglio, landmark, posa e latenza della webcam sono esclusi. La configurazione usa tutte le unità di calcolo consentite da Core ML. Il convertitore ha avvisato che TensorFlow 2.22 non rientra nelle versioni formalmente testate.

`blazegaze_replay.py ... --coreml OUTPUT.mlpackage` può usare la rete convertita mantenendo lo stesso preprocessore e lo stesso protocollo offline. [Procedura Apple di conversione](https://apple.github.io/coremltools/docs-guides/source/tensorflow-2.html)

Ripetizione ravvicinata sullo stesso P_02, passo 3 e apertura 0,12: TensorFlow 30,6 ms mediani e p95 33,1 ms, Core ML 26,8 e 30,1 ms. Entrambi: RMSE 0,1431, massimo 0,2247, massima oscillazione 0,3029. Il precedente valore 132,2 ms non è riprodotto nella ripetizione TensorFlow e non va usato come baseline di accelerazione. Core ML elimina solo una parte del costo totale e non riduce l'oscillazione. App live invariata.

## Verifica del filtro Swift su replay Core ML

Con passo 1, apertura 0,12 e stessa calibrazione affine, le predizioni di validazione sono state passate al filtro usato dalla build. `blazegaze_replay.py --export-fixations` esporta localmente la sequenza numerica facoltativa. Compilare il confrontatore con `swiftc -O Sources/GazeCore/Core.swift scripts/bench/FilterReplay.swift -o /tmp/filter-replay`, poi passargli il JSON. Il filtro riceve solo fotogrammi validi degli intervalli etichettati e usa i timestamp originali. I file allegati riportano misure per bersaglio, non sequenze di sguardo.

| Replay | RMSE grezzo → filtrato | Peggiore dispersione RMS grezza → filtrata |
|---|---:|---:|
| P_01 | 0,1784 → 0,1693 | 0,1308 → 0,0926 |
| P_02 | 0,1395 → 0,1414 | 0,3359 → 0,1557 |

Il filtro riduce la dispersione peggiore del 29% e del 54%, ma lascia l'errore dei centri dello stesso ordine. P_02 resta molto instabile. Sono fasi di fissazione offline e non misurano cambi di bersaglio, dwell o resa live. Nessun cambio alla build live in questa iterazione.

## Confronto con il modello pubblicato da MacGaze

Con il runtime Core ML impostato sulla CPU, il modello compilato della release MacGaze e la conversione locale hanno restituito output identici sui 32 input sintetici provati. Concordano anche nomi, forme e tipi degli input. L’esperimento riguarda soltanto la rete, senza confrontare preprocessing, calibrazione, filtro o latenza dell’app MacGaze.

Dopo aver estratto `blazegaze.mlmodelc.zip` dalla [release ufficiale](https://github.com/AACTools/MacGaze/releases/tag/v0.1.0-assets) e rigenerato il pacchetto locale con `scripts/bench/blazegaze_coreml.py`:

```sh
swift scripts/bench/CompareCoreML.swift /percorso/blazegaze.mlmodelc /percorso/blazegaze.mlpackage
```

[Output della prova](macgaze-coreml-parity.txt)

Lo script di replay accetta ora direttamente anche `--coreml /percorso/blazegaze.mlmodelc`. Con l’artefatto compilato della release MacGaze, video P02, passo 3 e apertura 0,12, si riproducono le metriche della conversione locale ai quattro decimali pubblicati: RMSE 0,1431, massimo 0,2247 e oscillazione RMS peggiore 0,3029. Il tempo osservato nel percorso di replay è 26,6 ms mediani e 30,0 ms p95. L’esperimento usa preprocessing e adattamento di WebEyeTrack/Sguardo, quindi non riproduce le metriche end-to-end di MacGaze. [Output del replay](p02-macgaze-compiled-replay.txt)
