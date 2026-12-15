#!/bin/zsh
# The body uses zsh-only syntax (`${0:A:h}`). If this file is started by another shell
# (double click, `sh scripts/...`), re-exec it under zsh instead of failing with
# "A: unbound variable".
if [ -z "${ZSH_VERSION:-}" ]; then exec /bin/zsh "$0" "$@"; fi
set -euo pipefail
cd "${0:A:h}/.."
check_dir=$(mktemp -d)
trap 'rm -rf -- "$check_dir"' EXIT
swiftc -whole-module-optimization -emit-module -emit-object -parse-as-library -module-name GazeCore \
    -emit-module-path "$check_dir/GazeCore.swiftmodule" Sources/GazeCore/*.swift -o "$check_dir/GazeCore.o"
clang -I Sources/CMediaPipe/include -I Sources/CMediaPipe/vendor -c Sources/CMediaPipe/SGIris.c -o "$check_dir/CMediaPipe.o"
swiftc -I Sources/CMediaPipe/include -I "$check_dir" -whole-module-optimization -emit-module -emit-object -parse-as-library -module-name GazeVision \
    -emit-module-path "$check_dir/GazeVision.swiftmodule" Sources/GazeVision/*.swift -o "$check_dir/GazeVision.o"
swiftc -I Sources/CMediaPipe/include -I "$check_dir" "$check_dir/GazeCore.o" "$check_dir/GazeVision.o" "$check_dir/CMediaPipe.o" Sources/Sguardo/{Model,KeyboardFlow,CalibrationFlow,MotionFlow,PursuitFlow,HealthFlow,GuidedFlow,DiagnosticLog,ScreenContext,ContextCompletion,ReplyFlow,Camera,TextInsertion,StatsLogger,CalibrationStore,Settings,DesktopControl}.swift \
    Checks/Composition/main.swift -o "$check_dir/composition"
"$check_dir/composition" --demo
"$check_dir/composition"
