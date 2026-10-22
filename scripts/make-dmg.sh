#!/usr/bin/env bash
# Builds VidGrab.app (release, with bundled tools) and packages it as build/VidGrab-<version>.dmg.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DMG="$ROOT/build/VidGrab-$VERSION.dmg"

"$ROOT/scripts/build-extension.sh"
"$ROOT/scripts/build-app.sh" release

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto --noextattr --noqtn --norsrc "$ROOT/build/VidGrab.app" "$STAGE/VidGrab.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read Me First.txt" <<'TEXT'
Install VidGrab

1. Drag VidGrab into the Applications folder.
2. Open VidGrab from Applications (not from this window), so the Chrome extension can find it.
3. The first time, macOS may say it can't verify the developer. Open System Settings >
   Privacy & Security, scroll down, and click "Open Anyway" next to VidGrab.
TEXT

rm -f "$DMG"
hdiutil create -quiet -volname "VidGrab $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULFO "$DMG"
echo "Built $DMG ($(du -h "$DMG" | cut -f1), sha256 $(shasum -a 256 "$DMG" | cut -d' ' -f1))"
