#!/bin/zsh
# The body uses zsh-only syntax (`${0:A:h}`). If this file is started by another shell
# (double click, `sh scripts/...`), re-exec it under zsh instead of failing with
# "A: unbound variable".
if [ -z "${ZSH_VERSION:-}" ]; then exec /bin/zsh "$0" "$@"; fi
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/checks
swiftc -O Sources/GazeCore/*.swift Checks/main.swift -o .build/checks/core-check
# The activity machine has its own checks, including a 4000-walk fuzzer: contradictory states
# were the cause of every stuck screen this week, and they are cheap to test in isolation.
swiftc -O Sources/GazeCore/*.swift Checks/activity/main.swift -o .build/checks/activity-check
.build/checks/activity-check
.build/checks/core-check
# The activity machine has its own checks, including a 4000-walk fuzzer: contradictory states
# were the cause of every stuck screen this week, and they are cheap to test in isolation.
swiftc -O Sources/GazeCore/*.swift Checks/activity/main.swift -o .build/checks/activity-check
.build/checks/activity-check
