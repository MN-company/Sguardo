#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -O Sources/GazeCore/ExperimentalKeyDecoder.swift Sources/GazeCore/StreamingKeyDecoder.swift Sources/GazeCore/DiagnosticSummary.swift Checks/Neural/main.swift -o "$work/check"
"$work/check"
