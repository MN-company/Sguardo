#!/usr/bin/env bash
# Independent consent-gated recorder; production Sguardo remains untouched.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $(uname -s) == Darwin ]] || { echo 'Requires macOS'; exit 2; }
swift build -c release --product gaze-record
BIN=$(swift build -c release --show-bin-path)
DEST="$HOME/Applications/Sguardo Research.app"
mkdir -p "$HOME/Applications"
STAGE=$(mktemp -d "$HOME/Applications/.sguardo-research.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Sguardo Research.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/gaze-record" "$APP/Contents/MacOS/gaze-record"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>gaze-record</string>
<key>CFBundleIdentifier</key><string>local.sguardo.research</string>
<key>CFBundleName</key><string>Sguardo Research</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSCameraUsageDescription</key><string>Video sperimentale del volto, solo dopo consenso, salvato sul Mac senza audio.</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
if [[ -d "$DEST" ]]; then mv "$DEST" "$STAGE/previous.app"; fi
mv "$APP" "$DEST"
if [[ "${SG_NO_OPEN:-0}" != 1 ]]; then open "$DEST"; fi
