# EXP-005 — Neural decisions and native inference contracts

Status: experimental, local only, no default tracker changes. Source development starts from EXP-004 on GitHub; local tests of the new isolated modules used the available b7cf9c0 bundle. Mac build and previous integration regression remain unverified here.

## Candidates and assets

- WebEyeTrack/BlazeGaze: https://github.com/RedForestAI/WebEyeTrack, paper https://arxiv.org/abs/2508.19544. Upstream code MIT. Inspected Python tracker, preprocessing and model signature at 75fbd2f5f784f2eb3a39675a8dcbf1b01c697f1c. Both Keras and Face Landmarker assets exist in that tree, pinned Git blob IDs in `blazegaze_replay.py`. Dataset and weight redistribution rights require separate verification (MPIIFaceGaze, GazeCapture, EyeDiap); do not ship assets. RGB input, 128x512 eye patch, 3D head vector, 3D face origin, 2D screen-centered output. Adapter disables upstream Kalman, rejects closed eyes and ambiguous face count; converts center origin to top-left. No adaptation on validation. Upstream uses mutable dataclass defaults; isolated Python 3.10 is the documented upstream baseline. Actual TensorFlow/MediaPipe package compatibility on the Mac has not been tested.
- Saccade.js: existing EXP-003 backend; no real-weight parity result yet. See https://github.com/jspsych/saccadejs.
- MacGaze: https://github.com/AACTools/MacGaze, reference for Core ML conversion and perspective normalization. README reports native pipeline and 8.1% mean error on a four-target recording, but high edge errors and MediaPipe latency; source license is MPL-2.0 in repository despite contradictory description. No code copied. Do not equate conversion parity or upstream results with Sguardo accuracy.
- GazeFollower: https://github.com/GanchengZhu/GazeFollower, paper https://doi.org/10.1145/3729410; separate candidate, not integrated. FAZE: https://github.com/NVlabs/few_shot_gaze, https://arxiv.org/abs/1905.01941; pretrained research weights available; NVIDIA license must be reviewed before use. No claims of performance here.

## New code

`neural_decisions.py` compares direct class prototypes, ridge, kernel ridge (nonlinear), geometric order and adaptive selection at 9/13/25/50 training fixations. Gaussian mass integrates the actual four-key rectangles. Neutral and outside are distinct. Confidence-like scores are not calibrated probabilities. All model selection and adaptive sampling use only training fixations; validation never enters model fitting. The adaptive replay assumes complete recorded training data, and selects target coordinates before consuming their features. It is not interactive calibration. Incomplete training fixations refuse an experiment. Agreement mixtures use the shared geometric order only; models can have correlated failures. Frame scores and isolated fixation dwell simulation are reported separately. Dwell requires a stable candidate, no credit through missing evidence, and a neutral release to rearm. The Swift decoder starts locked by default. It remains separate from the production dwell path and has not been integrated into the UI.

`DiagnosticSummary.swift` and `DiagnosticExport.swift` export selected numeric events from recent local logs, no exact timestamps, raw coordinates, text, video, or arbitrary free text. Inspect before sharing. Not a substitute for a full OS crash report.

`convert_blazegaze.py` verifies pinned Keras blob, strict input/output shape, converts to macOS 15+ FLOAT32 Core ML, and only saves the candidate after 24 synthetic parity checks (max absolute difference <= 0.001). No conversion executed in Linux. `BlazeGazeCoreML.swift` is a native inference wrapper for already normalized tensors, not the native face/eye homography pipeline. Conversion, Swift Apple SDK typechecking, real-image parity, CPU/ANE timing and native preprocessing remain gates. Keep Saccade and Vision comparison paths intact.

## Run the research (on Mac only after EXP-004 build gate)

Existing EXP-003 setup and recording. `run-session.sh` now also writes `decisions.json`. Optional BlazeGaze: prepare a trusted upstream clone outside tracked sources, check out the pinned commit, and prepare a compatible isolated Python 3.10 interpreter with TensorFlow/Keras 2.x, MediaPipe with `mediapipe.python`, numpy, scipy, OpenCV and PyAV. This is a dependency compatibility experiment, not a verified lockfile. No auto-download, no paid API. Example:

```sh
export SG_BLAZE_ROOT=/absolute/path/to/WebEyeTrack
export SG_BLAZE_PYTHON=/absolute/path/to/blaze-venv/bin/python
SG_RESEARCH_PYTHON="$PWD/.venv/bin/python" bash scripts/research/run-session.sh '/absolute/path/to/session' --neural
```

Verify exact git checkout and assets; failure is explicit. Never upload raw feature JSONL/video. Compare summary.json and decisions.json only after review. Optional Core ML conversion with compatible environment: `python scripts/research/convert_blazegaze.py "$SG_BLAZE_ROOT/python/webeyetrack/model_weights/blazegaze_mpiifacegaze.keras" runtime/blazegaze/blazegaze.mlpackage`. Do not replace active tracker. The native wrapper expects upstream tensor normalization and cannot be fed arbitrary Vision crops.

## Verified in isolated environment (Linux)

- `OPENBLAS_NUM_THREADS=1 python -m unittest discover -s scripts/research -p 'test_*.py'`: 18 passed (8 existing, 10 new), includes adapter mocks/hash not actual BlazeGaze inference.
- `bash scripts/check-neural.sh`: 19 native Swift checks passed (decoder and redacted export).
- `python -m py_compile scripts/research/*.py`, `bash -n scripts/research/run-session.sh`, Swift frontend parse for Apple-dependent new files: passed. Not equivalent to Mac typechecking.
- `OPENBLAS_NUM_THREADS=1 python scripts/research/bench_decisions.py --out /tmp/sg-synthetic-exp005.json`: four synthetic cases, two simulated trackers, 13 held-out episodes (8 key, 5 non-key), 50 training targets, shared geometric order. Correct/wrong activations for first simulated tracker and agreement fusion:

| Scenario | Direct | Linear ridge | Kernel ridge | Agreement |
|---|---:|---:|---:|---:|
| Clean | 6/0 | 8/0 | 8/0 | 6/0 |
| Nonlinear | 6/0 | 7/0 | 8/0 | 5/0 |
| Dropout (every fourth validation frame missing) | 0/0 | 0/0 | 0/0 | 0/0 |
| Shared in-support bias (0.43 x shift) | 0/2 | 0/5 | 0/5 | 0/2 |

Negative findings: direct classifier and conservative fusion sacrifice coverage; dropout policy is too strict for real interaction if loss is frequent; correlated bias defeats agreement and confidence. No promotion. A verified anchor/geometry fence must block selection after drift; score-based OOD alone cannot solve in-support bias. Next native implementation should add bounded pause rather than credit missing time, test neutral false releases and continuous sequences, and use an independent witness after suspected drift. Compare with current production dwell; do not lower accuracy gates. These synthetic tests do not establish human accuracy or actual latency.
