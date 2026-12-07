#!/bin/zsh
# The body uses zsh-only syntax (`${0:A:h}`). If this file is started by another shell
# (double click, `sh scripts/...`), re-exec it under zsh instead of failing with
# "A: unbound variable".
if [ -z "${ZSH_VERSION:-}" ]; then exec /bin/zsh "$0" "$@"; fi
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/checks
swiftc -O Sources/GazeCore/*.swift Checks/main.swift -o .build/checks/core-check
.build/checks/core-check
