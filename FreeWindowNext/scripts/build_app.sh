#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/FreeWindowNext.app"

echo "[1/5] Running FreeWindowNextCore unit tests..."
cd "$ROOT_DIR"
swift run FreeWindowNextTests

echo "[2/5] Building release binary (FreeWindowNext)..."
swift build -c release --product FreeWindowNext
RELEASE_BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="$RELEASE_BIN_DIR/FreeWindowNext"

echo "[3/5] Assembling $APP_DIR ..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/FreeWindowNext"
cp "$ROOT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/FreeWindowNext"

# Bundle SwiftPM resource bundle & direct SnoopySprites directory for zero-absolute-path loading
CORE_BUNDLE="$RELEASE_BIN_DIR/FreeWindowNext_FreeWindowNextCore.bundle"
if [ -d "$CORE_BUNDLE" ]; then
    cp -R "$CORE_BUNDLE" "$APP_DIR/Contents/Resources/"
fi
SPRITE_SRC="$ROOT_DIR/Sources/FreeWindowNextCore/Resources/SnoopySprites"
if [ ! -d "$SPRITE_SRC" ]; then
    echo "ERROR: Missing SnoopySprites asset directory at $SPRITE_SRC" >&2
    exit 1
fi
cp -R "$SPRITE_SRC" "$APP_DIR/Contents/Resources/SnoopySprites"
BUNDLED_PNG_COUNT="$(find "$APP_DIR/Contents/Resources/SnoopySprites" -name '*.png' | wc -l | tr -d ' ')"
if [ "$BUNDLED_PNG_COUNT" -lt 35 ]; then
    echo "ERROR: Expected >= 35 Snoopy sprite PNGs in app bundle, got $BUNDLED_PNG_COUNT" >&2
    exit 1
fi
echo "Bundled $BUNDLED_PNG_COUNT Snoopy sprite PNGs into $APP_DIR/Contents/Resources/SnoopySprites."

echo "[4/5] Verifying Info.plist purity (zero ScreenRecording / EventKit keys)..."
if grep -E "NSCalendarsUsageDescription|NSRemindersUsageDescription|NSScreenCapture" "$APP_DIR/Contents/Info.plist"; then
    echo "ERROR: Forbidden permission key found in Info.plist!" >&2
    exit 1
fi
echo "Info.plist purity OK."

SIGN_IDENTITY="${FREEWINDOW_SIGN_IDENTITY:-${CODESIGN_IDENTITY:-FreeWindow Local Dev}}"
SIGN_HASH="$(security find-identity -v -p codesigning 2>/dev/null | awk -v id="$SIGN_IDENTITY" '$0 ~ "\"" id "\"" {print $2; exit}')"

if [ -n "$SIGN_HASH" ]; then
    echo "[5/5] Codesigning $APP_DIR with '$SIGN_IDENTITY' ($SIGN_HASH) ..."
    codesign --force --deep --sign "$SIGN_HASH" "$APP_DIR"
else
    echo "WARNING: Signing identity '$SIGN_IDENTITY' not found; falling back to ad-hoc signing (TCC/Keychain may reset on rebuild)." >&2
    codesign --force --deep --sign - "$APP_DIR"
fi
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

echo "DONE: Built standalone bundle at $APP_DIR"
