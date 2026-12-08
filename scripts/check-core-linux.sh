#!/usr/bin/env bash
# Portable numerical/state verification only. Apple APIs and the app are not tested here.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) != Linux ]]; then echo 'Use scripts/check.sh on macOS'; exit 2; fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp Sources/GazeCore/*.swift "$work/"
sed -i '/^import CoreGraphics$/d; /^import ImageIO$/d' "$work/Core.swift"
cat > "$work/OrientationShim.swift" <<'SWIFT'
public enum CGImagePropertyOrientation: UInt32, Sendable {
    case up = 1, upMirrored, down, downMirrored, leftMirrored, right, rightMirrored, left
}
SWIFT
sed '/^import CoreGraphics$/d' Checks/main.swift > "$work/main.swift"
swiftc -O "$work"/*.swift -o "$work/check"
"$work/check"
cp Checks/activity/main.swift "$work/main.swift"
swiftc -O "$work"/*.swift -o "$work/activity"
"$work/activity"
