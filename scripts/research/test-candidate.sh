#!/usr/bin/env bash
# Build gate + independent local research recorder. Never replaces Sguardo.app.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(uname -s) == Darwin ]] || { echo 'Requires macOS'; exit 2; }
mode=${1:-prepare}
case "$mode" in
  prepare)
    swift build
    bash scripts/check.sh
    bash scripts/check-composition.sh
    bash scripts/check-neural.sh
    swift test
    swift run -c release gaze-bench --all
    bash scripts/research/setup-local.sh "${SG_PYTHON:-python3.12}"
    bash scripts/build-research-app.sh
    printf '%s\n' 'Complete one recording; then run the replay command with its absolute session directory.'
    ;;
  replay)
    session=${2:?Pass the absolute recording directory}
    [[ -x .venv/bin/python ]] || { echo 'Run prepare first'; exit 2; }
    SG_RESEARCH_PYTHON="$PWD/.venv/bin/python" bash scripts/research/run-session.sh "$session" --neural
    ;;
  *)
    echo 'Usage: test-candidate.sh prepare | replay ABSOLUTE_SESSION_DIRECTORY'
    exit 2
    ;;
esac
