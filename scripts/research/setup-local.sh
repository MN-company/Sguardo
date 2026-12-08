#!/usr/bin/env bash
# Explicit opt-in setup; downloads public weights and Python packages only.
set -euo pipefail
cd "$(dirname "$0")/../.."
PYTHON=${1:-python3.12}
"$PYTHON" -m venv .venv
.venv/bin/python -m pip install -r scripts/research/requirements.txt
mkdir -p runtime/mediapipe
SHA=64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff
FILE=runtime/mediapipe/face_landmarker.task
if [[ ! -f "$FILE" ]] || ! printf '%s  %s\n' "$SHA" "$FILE" | shasum -a 256 -c -; then
    TMP=$(mktemp runtime/mediapipe/.download.XXXXXX)
    trap 'rm -f "$TMP"' EXIT
    curl --fail --location --proto '=https' --tlsv1.2 --max-time 180 https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task -o "$TMP"
    printf '%s  %s\n' "$SHA" "$TMP" | shasum -a 256 -c -
    mv "$TMP" "$FILE"
fi
bash scripts/research/fetch-saccade-model.sh
.venv/bin/python -m unittest discover -s scripts/research -p 'test_*.py'
printf '%s\n' 'Local research environment prepared. Native MediaPipe dylib is a separate optional dependency.'
