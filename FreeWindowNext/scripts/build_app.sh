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
BIN_PATH="$(swift build -c release --show-bin-path)/FreeWindowNext"

echo "[3/5] Assembling $APP_DIR ..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/FreeWindowNext"
cp "$ROOT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/FreeWindowNext"

echo "[4/5] Verifying Info.plist purity (zero ScreenRecording / EventKit keys)..."
if grep -E "NSCalendarsUsageDescription|NSRemindersUsageDescription|NSScreenCapture" "$APP_DIR/Contents/Info.plist"; then
    echo "ERROR: Forbidden permission key found in Info.plist!" >&2
    exit 1
fi
echo "Info.plist purity OK."

echo "[5/5] Ad-hoc codesigning $APP_DIR ..."
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --verbose=2 "$APP_DIR"

echo "DONE: Built standalone bundle at $APP_DIR"
