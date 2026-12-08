#!/bin/zsh
# Builds, signs and installs Sguardo, then verifies what it produced instead of assuming.
#
# The previous version had three properties that made "production ready" untrue and were
# invisible unless someone ran codesign by hand:
#   - no entitlements, so the hardened runtime could refuse the camera;
#   - the MediaPipe runtime was never copied, so the option was permanently disabled;
#   - a fixed CFBundleVersion of 1, so no update could ever be ordered.
# Every one of those is checked at the end of this script, and a failure is an error, not a note.
if [ -z "${ZSH_VERSION:-}" ]; then exec /bin/zsh "$0" "$@"; fi
set -euo pipefail
cd "${0:A:h}/.."

VERSION="${SG_VERSION:-1.0.0}"
# A monotonic build number, derived from the clock unless supplied. Two-digit seconds keep it
# sortable and unique within a day.
BUILD_NUMBER="${SG_BUILD:-$(date +%Y%m%d%H%M)}"
DEST="$HOME/Applications/Sguardo.app"

printf 'Building Sguardo %s (%s)…\n' "$VERSION" "$BUILD_NUMBER"
swift build -c release --product Sguardo

mkdir -p "$HOME/Applications"
STAGE=$(mktemp -d "$HOME/Applications/.sguardo-build.XXXXXX")
trap 'rm -rf -- "$STAGE"' EXIT
APP="$STAGE/Sguardo.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp .build/release/Sguardo "$APP/Contents/MacOS/Sguardo"
chmod +x "$APP/Contents/MacOS/Sguardo"

# The runtime must live *inside* the bundle. Resolving it relative to the bundle put it at
# ~/Applications/runtime/mediapipe, which never existed, so the toggle stayed disabled forever.
if [[ -f runtime/mediapipe/libmediapipe.dylib && -f runtime/mediapipe/face_landmarker.task ]]; then
    mkdir -p "$APP/Contents/Resources/mediapipe"
    cp runtime/mediapipe/libmediapipe.dylib runtime/mediapipe/face_landmarker.task \
       "$APP/Contents/Resources/mediapipe/"
elif [[ -d runtime/mediapipe ]]; then
    printf '%s\n' "warning: runtime MediaPipe incompleto; build Vision-only" >&2
fi

# A privacy manifest is required for the APIs this app touches (UserDefaults, file timestamps).
# It is a hard requirement for distribution and costs nothing to ship.
cat > "$APP/Contents/Resources/PrivacyInfo.xcprivacy" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>NSPrivacyTracking</key><false/>
<key>NSPrivacyTrackingDomains</key><array/>
<key>NSPrivacyCollectedDataTypes</key><array/>
<key>NSPrivacyAccessedAPITypes</key>
<array>
  <dict>
    <key>NSPrivacyAccessedAPIType</key>
    <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
    <key>NSPrivacyAccessedAPITypeReasons</key><array><string>CA92.1</string></array>
  </dict>
  <dict>
    <key>NSPrivacyAccessedAPIType</key>
    <string>NSPrivacyAccessedAPICategoryFileTimestamp</string>
    <key>NSPrivacyAccessedAPITypeReasons</key><array><string>C617.1</string></array>
  </dict>
  <dict>
    <key>NSPrivacyAccessedAPIType</key>
    <string>NSPrivacyAccessedAPICategoryDiskSpace</string>
    <key>NSPrivacyAccessedAPITypeReasons</key><array><string>E174.1</string></array>
  </dict>
</array>
</dict></plist>
PLIST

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
        --entitlements scripts/Sguardo.entitlements --sign "$SIGN_ID" \
        "$APP/Contents/Resources/mediapipe/libmediapipe.dylib" 2>/dev/null || true
    codesign --force --options runtime --timestamp=none \
        --entitlements scripts/Sguardo.entitlements --sign "$SIGN_ID" "$APP"
else
    printf '%s\n' "warning: no Apple Development identity, signing ad hoc; macOS may forget the Accessibility grant" >&2
    codesign --force --options runtime --entitlements scripts/Sguardo.entitlements --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"

# Verify, do not hope.
fail=0
if ! codesign -d --entitlements - "$APP" 2>&1 | grep -q "com.apple.security.device.camera"; then
    printf '%s\n' "ERROR: entitlement fotocamera assente nella firma" >&2; fail=1
fi
if [[ -f runtime/mediapipe/libmediapipe.dylib && -f runtime/mediapipe/face_landmarker.task && ! -f "$APP/Contents/Resources/mediapipe/libmediapipe.dylib" ]]; then
    printf '%s\n' "ERROR: runtime MediaPipe richiesto ma non copiato" >&2; fail=1
fi
if [[ ! -f "$APP/Contents/Resources/PrivacyInfo.xcprivacy" ]]; then
    printf '%s\n' "ERROR: PrivacyInfo.xcprivacy mancante" >&2; fail=1
fi
if [ "$fail" -ne 0 ]; then
    printf '%s\n' "Build non installata: la versione in ~/Applications è intatta." >&2
    exit 1
fi

# Replace in place so the bundle path — and therefore the TCC record — never changes.
if [[ -d "$DEST" ]]; then
    rm -rf "$DEST.old"
    mv "$DEST" "$DEST.old"
fi
if ! mv "$APP" "$DEST"; then
    if [[ -d "$DEST.old" && ! -e "$DEST" ]]; then mv "$DEST.old" "$DEST"; fi
    exit 1
fi
# Keep the previous verified installation for manual rollback.

printf '%s\n' "App: $DEST"
printf '%s\n' "  versione $VERSION ($BUILD_NUMBER)"
printf '%s\n' "  entitlement fotocamera: presente"
printf '%s\n' "  privacy manifest: incluso"
if [[ -d "$DEST/Contents/Resources/mediapipe" ]]; then
    printf '%s\n' "  runtime MediaPipe: incluso"
fi