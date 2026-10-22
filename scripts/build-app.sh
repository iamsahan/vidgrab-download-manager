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

# Bundled yt-dlp, Deno and ffmpeg: pinned and checksum-verified by fetch-tools.py. They keep their
# publishers' signatures and are sealed into the app's signature as resources.
# Set BUNDLE_TOOLS=0 for a quick build that uses Homebrew's tools instead.
if [ "${BUNDLE_TOOLS:-1}" = "1" ]; then
  /usr/bin/python3 -I "$ROOT/scripts/fetch-tools.py"
  mkdir -p "$APP/Contents/Resources/bin"
  cp "$ROOT/build/tools/bin/"* "$APP/Contents/Resources/bin/"
  cp "$ROOT/build/tools/THIRD_PARTY_NOTICES.txt" "$APP/Contents/Resources/"
fi

# The Chrome extension, copied out by the app on launch so Chrome's folder picker can reach it.
if [ -f "$ROOT/extension/dist/manifest.json" ]; then
  cp -R "$ROOT/extension/dist" "$APP/Contents/Resources/Extension"
else
  echo "warning: extension/dist not built; run make ext to include the Chrome extension" >&2
fi

# Built-in Google client ID from config/cloud.env (kept out of git). Users then only click Connect.
if [ -f "$ROOT/config/cloud.env" ]; then
  GOOGLE_CLIENT_ID="$(grep -E '^GOOGLE_CLIENT_ID=' "$ROOT/config/cloud.env" | head -1 | cut -d= -f2- | tr -d '"'"'"' \t\r')"
  if [[ "$GOOGLE_CLIENT_ID" =~ ^[A-Za-z0-9-]+\.apps\.googleusercontent\.com$ ]]; then
    /usr/libexec/PlistBuddy -c "Add :VGGoogleClientID string $GOOGLE_CLIENT_ID" "$APP/Contents/Info.plist"
    echo "Built-in Google client ID: set"
  elif [ -n "$GOOGLE_CLIENT_ID" ]; then
    echo "warning: GOOGLE_CLIENT_ID in config/cloud.env doesn't look like a Google client ID; skipped" >&2
  fi
fi

# Strip extended attributes (quarantine, provenance) before signing; installers would otherwise
# carry them as stray "._" files inside the bundle.
xattr -cr "$APP"

# Sign inside-out with the hardened runtime. Ad hoc for local use; swap "-" for a
# Developer ID identity (and notarize) when distributing.
codesign --force --sign - --options runtime "$APP/Contents/MacOS/vidgrab-host"
codesign --force --sign - --options runtime "$APP"
codesign --verify --strict "$APP"

echo "Built $APP ($VERSION, build $BUILD_NUMBER, $CONFIG)"
