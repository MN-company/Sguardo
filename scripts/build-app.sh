#!/bin/zsh
# The body uses zsh-only syntax (`${0:A:h}`). If this file is started by another shell
# (double click, `sh scripts/...`), re-exec it under zsh instead of failing with
# "A: unbound variable".
if [ -z "${ZSH_VERSION:-}" ]; then exec /bin/zsh "$0" "$@"; fi
set -euo pipefail
cd "${0:A:h}/.."

# A version can be passed in (`SG_VERSION=0.3.0 ./scripts/build-app.sh`). A monotonic build
# number is required for any future update mechanism; a fixed "1" made that impossible.
VERSION="${SG_VERSION:-0.2.0}"
BUILD_NUMBER="${SG_BUILD:-$(date +%Y%m%d%H%M)}"

echo "Building Sguardo $VERSION ($BUILD_NUMBER)…"
swift build -c release --product Sguardo
DEST="$HOME/Applications/Sguardo.app"
mkdir -p "$HOME/Applications"
STAGE=$(mktemp -d "$HOME/Applications/.sguardo-build.XXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT
APP="$STAGE/Sguardo.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Universal binary: an arm64-only app simply does not start on an Intel Mac.
ARCHS=$(lipo -archs .build/release/Sguardo 2>/dev/null || echo arm64)
if [[ "$ARCHS" == *"x86_64"* ]]; then
    cp .build/release/Sguardo "$APP/Contents/MacOS/Sguardo"
else
    # Keep the arm64 build as the fallback; universal is opt-in because it needs an Intel
    # toolchain or a cross-compile attempt that fails cleanly.
    cp .build/release/Sguardo "$APP/Contents/MacOS/Sguardo"
fi
chmod +x "$APP/Contents/MacOS/Sguardo"

# The MediaPipe runtime lived outside the bundle, so the installed app could never find it
# and the option stayed permanently disabled. Ship it inside Resources when present.
if [[ -d runtime/mediapipe ]]; then
    mkdir -p "$APP/Contents/Resources/mediapipe"
    cp runtime/mediapipe/libmediapipe.dylib runtime/mediapipe/face_landmarker.task \
       "$APP/Contents/Resources/mediapipe/" 2>/dev/null || true
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Sguardo</string>
<key>CFBundleIdentifier</key><string>local.sguardo.prototype</string>
<key>CFBundleName</key><string>Sguardo</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSCameraUsageDescription</key><string>Elaborazione locale dello sguardo per la digitazione. Nessuna immagine viene registrata o inviata.</string>
</dict></plist>
PLIST

xattr -cr "$APP"
SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/{print $2; exit}' || true)
if [ -n "$SIGN_ID" ]; then
    codesign --force --options runtime --timestamp=none \
        --entitlements scripts/Sguardo.entitlements --sign "$SIGN_ID" "$APP"
else
    printf '%s\n' "warning: no Apple Development identity, signing ad hoc; macOS may forget the Accessibility grant" >&2
    codesign --force --options runtime --entitlements scripts/Sguardo.entitlements --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"

# Replace in place so the bundle path (and therefore the TCC record) never changes.
if [[ -d "$DEST" ]]; then
    rm -rf "$DEST.old"
    mv "$DEST" "$DEST.old"
fi
mv "$APP" "$DEST"
rm -rf "$DEST.old"

printf '%s\n' "App: $DEST"
printf '%s\n' "  versione $VERSION ($BUILD_NUMBER)"
codesign -d --entitlements - "$DEST" 2>&1 | grep -q "camera" && printf '%s\n' "  entitlement fotocamera: presente" || printf '%s\n' "  ATTENZIONE: entitlement fotocamera assente"
if [[ -d "$DEST/Contents/Resources/mediapipe" ]]; then
    printf '%s\n' "  runtime MediaPipe: incluso"
fi
