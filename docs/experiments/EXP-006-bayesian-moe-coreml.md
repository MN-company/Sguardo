# EXP-006 — Bayesian decoder, adaptive MoE and real-tensor Core ML replay

Candidate only, not a production release. The native Swift implementation is a standalone GazeCore component, not yet wired to live typing; the offline Python decoder and fusion are exercised by the paired research replay. No production thresholds changed.

- BoundedBayesianDecoder / BoundedBayesianKeyDecoder: time-dependent Markov transition and tempered likelihood; short missing frames pause dwell with no clock credit, longer loss clears evidence, neutral release is explicit, and externally invalidated anchor locks selection. The independent geometry witness that supplies anchor validity is NOT yet connected in live use. Scores are not calibrated emissions. Native starts locked; isolated offline fixation tests start unlocked.
- Adaptive MoE: whole-training-fixation CV accuracy times current top-two confidence margin; at least two confident experts; any confident disagreement vetoes, weak experts abstain. Same upstream model running on Core ML and Keras is one expert only. Shared bias can still produce wrong keys; never infer statistical independence from agreement.
- Core ML: use existing convert_blazegaze.py synthetic tensor parity gate, then optionally SG_COREML_MODEL on replay. The adapter replaces the pinned upstream infer_fn only, retaining the upstream RGB/eye/pose pipeline. Every actual tensor is compared against Keras with max abs error <= 0.001; mismatch aborts. Report includes inference median/p95 excluding first call, real-tensor parity, no claim of ANE placement or speedup. The output is local and not a second MoE vote. Native wrapper still requires a validated native preprocessing path. No pretrained assets redistributed.

## Verified here

Executed three new Python unit tests and eight new native Swift checks in isolated Linux copies of the new code and minimal dependencies: short 25% periodic dropout with stable evidence, long gap, anchor lock/release, weak expert, dissent, invalid reliability/single-expert behavior. All passed. These were isolated checks, not a full repository run. Full macOS build, full research suite, video replay, Core ML conversion and actual runtime parity remain unverified. No human accuracy claim. The previous synthetic shared-bias failures remain open.

## Candidate on Mac

Use a separate git worktree, so local changes and the existing app stay intact. From candidate checkout:

    bash scripts/research/test-candidate.sh prepare

Runs build, existing regression gates, neural checks, synthetic bench, explicit public dependency setup (Python 3.12 default, override SG_PYTHON), and opens the independent consent-gated recorder. If any gate fails, stop and retain the output. After completing a single session:

    bash scripts/research/test-candidate.sh replay '/absolute/session/directory'

Share only summary.json and decisions.json (and coreml-parity.json if enabled), after reviewing. Raw video and per-frame exports stay local.

### Optional BlazeGaze/Core ML
BlazeGaze requires pinned upstream clone and a separately compatible local Python/TensorFlow/MediaPipe environment as in EXP-005-neural-decisions.md, plus coremltools for Core ML. This environment has not been validated; no automated install or paid API. The convert script checks the pinned Keras blob and synthetic parity before producing the package. With SG_BLAZE_ROOT and SG_BLAZE_PYTHON set and an unused package output path:

    "$SG_BLAZE_PYTHON" scripts/research/convert_blazegaze.py "$SG_BLAZE_ROOT/python/webeyetrack/model_weights/blazegaze_mpiifacegaze.keras" "$PWD/runtime/blazegaze/blazegaze.mlpackage"
    export SG_COREML_MODEL="$PWD/runtime/blazegaze/blazegaze.mlpackage"
    bash scripts/research/test-candidate.sh replay '/absolute/session/directory'

An unavailable or failed Core ML experiment is an explicit failure, not a hidden fallback result. Keep the ordinary tracker available by replaying without SG_COREML_MODEL. macOS 15+ is required for the existing converted model.
