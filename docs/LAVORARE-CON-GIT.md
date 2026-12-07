# Lavorare su questo repository

## Stato

Il progetto è sotto Git dal 7 dicembre 2026, ramo `main`. Prima di quel momento non aveva
cronologia, e una modifica distruttiva ha cancellato `select()` e metà di `tiles()` da
`KeyboardFlow.swift`: circa trecento righe, ricostruite dai test. Da qui in avanti ogni cambio
ha un punto di ritorno.

## Il primo comando, sempre

```sh
git status
```

Se il working tree non è pulito e non ricordi perché, **non modificare niente**: prima committa
o scarta. Un `git diff` con modifiche che non riconosci è l'unico momento in cui Git non aiuta.

## Cosa entra nel repository

Tracciato:
- `Sources/`, `Checks/`, `Tests/`, `scripts/`
- `Package.swift`, `README.md`, `docs/`, `reports/`
- `Sources/CMediaPipe/vendor/LICENSE` — obbligatorio: gli header vendorizzati sono Apache 2.0

Escluso, e il motivo:
- `.build/`, `dist/` — prodotti di compilazione, ricostruibili
- `runtime/` — binari MediaPipe grandi e fissati a una release precisa
- `graphify-out/` — si rigenera con `graphify update .`, cambia a ogni modifica
- `*.jsonl`, `guided-test.csv` — log e report locali della macchina

Se un file escluso serve a qualcun altro, va scritto in `docs/` come istruzione di download, non
committato come binario.

## Il flusso di lavoro

```sh
git switch -c nome-del-lavoro     # un ramo per ogni cambiamento che non è banale
# ... modifiche ...
./scripts/check.sh                # dieci secondi, copre gli algoritmi
./scripts/check-composition.sh    # utile quando tocchi Model o la tastiera
git add -A && git commit          # l'hook blocca se i test non passano
```

Per lavori che toccano più file o una ricostruzione: **commit piccoli**. Un commit che fa una
cosa sola si può annullare con un comando; un commit che ne fa sette si annulla solo a mano.

## L'hook di pre-commit

`scripts/pre-commit` è versionato; `.git/hooks/pre-commit` ne è una copia. Blocca il commit se:
- la build fallisce;
- `check.sh` fallisce;
- `check-composition.sh` fallisce (solo quando cambiano `Sources/Sguardo`, i suoi test o lo
  script).

Per reinstallarlo su una macchina nuova:

```sh
cp scripts/pre-commit .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit
```

Un commit di emergenza che salta l'hook è possibile con `git commit --no-verify`, e va usato solo
quando il test rotto è il motivo del commit (per esempio un commit che aggiunge il test rosso di
una regressione appena scoperta). Va detto nel messaggio.

## Convenzione dei messaggi

Un tipo, un ambito, un subject sotto i 50 caratteri:

```
fix(calibration): reset the GCV score between Huber passes
feat(keyboard): add undo-and-continue recovery
docs: record the audit findings and what remains open
```

Il corpo spiega **perché**, non cosa: il cosa è nel diff. Quando una modifica corregge un
difetto, il corpo dice come è stato riprodotto.

## Trovare una regressione

```sh
git bisect start
git bisect bad                 # la versione attuale è rotta
git bisect good <commit-buono> # l'ultima che funzionava
# a ogni passo: ./scripts/check.sh && git bisect good || git bisect bad
git bisect reset
```

Funziona solo perché ogni commit passa l'hook. È il motivo per cui l'hook esiste.

## Cosa NON fare

- **Non riscrivere la storia** (`rebase -i`, `filter-branch`) su `main` se il progetto serve a
  qualcuno oltre a te: i testi diventano irrecuperabili dopo un reset sbagliato.
- **Non committare binari** anche quando sono piccoli: il repository raddoppia a ogni
  ricostruzione.
- **Non usare `git add .` in fretta** dopo una modifica distruttiva: serve `git diff` prima, per
  vedere cosa è cambiato davvero.