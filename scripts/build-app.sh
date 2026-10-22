#!/usr/bin/env bash
# Builds build/VidGrab.app from the Swift package and signs it ad hoc (no Apple account needed).
# Usage: scripts/build-app.sh [debug|release]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
PACKAGE="$ROOT/mac"
APP="$ROOT/build/VidGrab.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)"

swift build --package-path "$PACKAGE" -c "$CONFIG" --product VidGrab
swift build --package-path "$PACKAGE" -c "$CONFIG" --product vidgrab-host
BIN="$(swift build --package-path "$PACKAGE" -c "$CONFIG" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/VidGrab" "$APP/Contents/MacOS/VidGrab"
cp "$BIN/vidgrab-host" "$APP/Contents/MacOS/vidgrab-host"
cp "$PACKAGE/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" "$PACKAGE/Support/Info.plist" > "$APP/Contents/Info.plist"

# Sign inside-out with the hardened runtime. Ad hoc for local use; swap "-" for a
# Developer ID identity (and notarize) when distributing.
codesign --force --sign - --options runtime "$APP/Contents/MacOS/vidgrab-host"
codesign --force --sign - --options runtime "$APP"
codesign --verify --strict "$APP"

echo "Built $APP ($VERSION, build $BUILD_NUMBER, $CONFIG)"
