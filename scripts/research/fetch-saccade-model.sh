#!/usr/bin/env bash
# Explicit setup operation; never called automatically by app or research inference.
set -euo pipefail
cd "$(dirname "$0")/../.."
DIR=runtime/saccade
mkdir -p "$DIR"
SHA=5a1a111e37f97bd50fcffccbf6498bf377700d27cd4e3ea5bc5d237541a3c73a
URL=https://saccade.jspsych.org/models/eye-embedding/1.0.0/eye_embedding.onnx
if [[ -f "$DIR/eye_embedding.onnx" ]] && (cd "$DIR"; printf '%s  %s\n' "$SHA" eye_embedding.onnx | shasum -a 256 -c -); then exit 0; fi
TMP=$(mktemp "$DIR/.download.XXXXXX")
trap 'rm -f "$TMP"' EXIT
curl --fail --location --proto '=https' --tlsv1.2 --max-time 180 "$URL" -o "$TMP"
printf '%s  %s\n' "$SHA" "$TMP" | shasum -a 256 -c -
mv "$TMP" "$DIR/eye_embedding.onnx"
