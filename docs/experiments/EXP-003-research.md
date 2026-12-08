# EXP-003 — Paired local eye-tracking laboratory

## Scope and status

Production remains Swift/macOS. Python is an explicit research-only environment. No network is used during acquisition or inference; public assets/dependencies are downloaded only by setup. No tracker or shortened calibration is promoted from synthetic results. Rust is deferred until a measured bottleneck warrants FFI or a cross-platform core. No paid inference API is used.

This branch retains the audit bundle history (049fd05 code baseline, subsequent audit commits beb9cc2 and ab33ea9), adds P0/P1 fixes and EXP-003. The latter adds a corrected Vision crop coordinate conversion, frame freshness fence, optional resolution selection, shadow mode, experimental standardized Householder QR ridge/Huber, nested 9/13/25/50 calibration comparison, consent-gated local recording and a paired offline neural evaluation path. Full production integration of Saccade.js/Core ML, adaptive calibration and uncertainty-based dwell are NOT completed. A personal model has not been trained on real data; PCA/MLP is an experimental comparison only. Severe systematic bias remains an open issue: independent verification and abstention are required before promotion.

## Build and test gate (macOS)

```sh
swift build
./scripts/check.sh
./scripts/check-composition.sh
swift run -c release gaze-bench --all
```

Do not install or collect until these pass. Linux can exercise the pure Swift core after a temporary CoreGraphics/ImageIO orientation shim; it cannot establish AVFoundation, AppKit, TCC or actual camera correctness. The recording app, native replay and neural dependencies require a real Mac build. Swift parse is not type checking against Apple SDKs.

## One paired recording (after the build gate)

```sh
bash scripts/research/setup-local.sh python3.12
bash scripts/build-research-app.sh
```

The separate research app requests explicit consent. Sit comfortably with ordinary lighting, keep the board visible, and fixate each displayed target until it changes. Do not follow a moving target during its transition. The fixed board collects 50 calibration and 13 distinct verification targets; H264 video and manifest stay under `~/Library/Application Support/Sguardo/ResearchSessions/` with restricted directory permissions. No microphone, no upload, no automatic recording in the production app. The recorded target and camera PTS use a host-clock alignment; this is not optical end-to-end latency ground truth. Report dizziness, discomfort or failure; stop if needed. Avoid sharing the raw video. For repeat sessions use a different recording, then compare the same trackers across sessions, rather than treating adjacent frames as independent people or sessions.

```sh
SG_RESEARCH_PYTHON="$PWD/.venv/bin/python" bash scripts/research/run-session.sh '/absolute/path/to/session' --neural
```

The script compares baseline Vision, Vision pose, Vision refined, native MediaPipe (only if the optional dylib and model are available) and the Saccade.js model with MediaPipe crop. The explicit setup checks published eye-model SHA-256 and the supplied audit face-model SHA-256. The native dylib is not included; follow README's native runtime instructions. The script refuses mismatched frame IDs/timestamps; it reports individual and common-support metrics, wrong regions, abstentions, coverage, jitter, RMSE, processing duration, and optional MLP comparison. Validation is held out from parameter selection; nested training subsets are selected geometrically. Do not choose a final tracker on a single repeatedly consulted validation session; obtain a separate confirmation session. Frame-region correctness is not a dwell or typing accuracy measure. Share only `summary.json` after inspection, not per-frame features/recordings.

## Production checks / rollback

`./scripts/build-app.sh` preserves one previous app at `~/Applications/Sguardo.app.old`. Close the app before replacing it or rolling back. Shadow mode (`open -a "$HOME/Applications/Sguardo.app" --args --shadow`) prevents text insertion and screen context capture; it is intended for interactive calibration/typing tests without affecting other applications. Capture height experiments use `--capture-size 480`, `720`, or `1080` in separate runs; experimental resolution profiles are not reused. The requested and actual format can differ. Compare capture age and processing duration separately. Camera-to-display and dwell activation need separate measurement.

## References / parity

- Apple Vision: https://developer.apple.com/documentation/vision/vnfacelandmarkregion2d (landmark coordinate contract).
- Saccade.js: https://github.com/jspsych/saccadejs, preprocessing pinned to commit 69ad2c4; eye embedding model v1.0.0, model signature and published hash verified from upstream documentation, binary not downloaded/executed in this environment. Python OpenCV preprocessing is a candidate reference; compare against upstream golden tensors before claiming parity. MediaPipe Python/native versions are not assumed numerically identical.
- ONNX Runtime: https://onnxruntime.ai/ ; Apple Core ML: https://developer.apple.com/documentation/coreml .

Promotion requires repeat real sessions, independent verification, improved region accuracy/coverage without unacceptable false activations or latency regression, and explicit review. No claims of human accuracy are made from unit tests.
