#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
SESSION=${1:?Usage: run-session.sh ABSOLUTE_SESSION_DIRECTORY [--neural]}
[[ "$SESSION" = /* && -f "$SESSION/session.mov" && -f "$SESSION/fixations.json" ]] || { echo 'Missing session recording/manifest'; exit 2; }
PYTHON=${SG_RESEARCH_PYTHON:-python3}
MODE=${2:-}
OUT=$(mktemp -d "$SESSION/replay.XXXXXX")
chmod 700 "$OUT"
swift build -c release --product gaze-replay
BIN="$(swift build -c release --show-bin-path)/gaze-replay"
DATASETS=()
run_native() {
    local name=$1; shift
    # A failed fit still yields dropout information if every annotated frame was decoded.
    if ! "$BIN" "$SESSION/session.mov" "$SESSION/fixations.json" --experiment --frames-jsonl "$OUT/$name.jsonl" "$@" >"$OUT/$name.txt" 2>&1; then
        echo "Tracker $name: fit/replay failed; check $OUT/$name.txt" >&2
    fi
    [[ -s "$OUT/$name.jsonl" ]] && DATASETS+=("$name=$OUT/$name.jsonl")
}
run_native vision
run_native vision_pose --vision-pose
run_native vision_refined --vision-refined
if [[ -f runtime/mediapipe/libmediapipe.dylib && -f runtime/mediapipe/face_landmarker.task ]]; then
    run_native mediapipe --iris-runtime "$PWD/runtime/mediapipe"
else
    echo 'MediaPipe native unavailable; not counted as tested.' >&2
fi
if [[ "$MODE" == --neural ]]; then
    [[ -f runtime/mediapipe/face_landmarker.task && -f runtime/saccade/eye_embedding.onnx ]] || { echo 'Neural assets missing; run explicit setup first.'; exit 2; }
    "$PYTHON" scripts/research/saccade_replay.py "$SESSION/session.mov" "$SESSION/fixations.json" \
        --face-model runtime/mediapipe/face_landmarker.task --eye-model runtime/saccade/eye_embedding.onnx --out "$OUT/saccade.jsonl"
    DATASETS+=("saccade=$OUT/saccade.jsonl")
fi
# BlazeGaze is an additional explicit opt-in, using an isolated Python environment.
if [[ -n "${SG_BLAZE_ROOT:-}" ]]; then
    "${SG_BLAZE_PYTHON:?Set SG_BLAZE_PYTHON to the compatible isolated interpreter}" scripts/research/blazegaze_replay.py \
        "$SESSION/session.mov" "$SESSION/fixations.json" --upstream "$SG_BLAZE_ROOT" --out "$OUT/blazegaze.jsonl"
    DATASETS+=("blazegaze=$OUT/blazegaze.jsonl")
fi
# Core ML is optional and must be compared on the identical original tensors.
if [[ -n "${SG_COREML_MODEL:-}" ]]; then
    swift build -c release --product gaze-coreml-check
    NATIVE="$(swift build -c release --show-bin-path)/gaze-coreml-check"
    "${SG_BLAZE_PYTHON:?Set SG_BLAZE_PYTHON}" scripts/research/blazegaze_replay.py \
        "$SESSION/session.mov" "$SESSION/fixations.json" --upstream "${SG_BLAZE_ROOT:?Set SG_BLAZE_ROOT}" \
        --coreml-model "$SG_COREML_MODEL" --parity-out "$OUT/coreml-parity.json" \
        --native-parity-bin "$NATIVE" --native-parity-out "$OUT/coreml-native-parity.json" --out "$OUT/coreml.jsonl"
    # Keras and Core ML are the same expert: use them for parity, never as
    # two independent votes in the mixture. Keep the native export separate.
    echo "Core ML parity and timings: $OUT/coreml-parity.json"
fi
[[ ${#DATASETS[@]} -ge 2 ]] || { echo 'Fewer than two completed tracker exports'; exit 2; }
"$PYTHON" scripts/research/paired_eval.py "${DATASETS[@]}" --out "$OUT/summary.json" --mlp --direct
"$PYTHON" scripts/research/neural_decisions.py "${DATASETS[@]}" --out "$OUT/decisions.json"
printf 'Numeric comparison: %s\nRaw feature data stays in the session directory. Do not upload it automatically.\n' "$OUT/summary.json"
printf 'Decision comparison: %s\n' "$OUT/decisions.json"
