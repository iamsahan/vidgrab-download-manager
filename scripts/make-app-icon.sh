#!/usr/bin/env bash
# Renders mac/Support/AppIcon.icns from scripts/make-icons.swift (same artwork as the extension).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swift "$ROOT/scripts/make-icons.swift" "$WORK/png" 16 32 64 128 256 512 1024
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"
for size in 16 32 128 256 512; do
  cp "$WORK/png/icon$size.png" "$SET/icon_${size}x${size}.png"
  cp "$WORK/png/icon$((size * 2)).png" "$SET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$SET" -o "$ROOT/mac/Support/AppIcon.icns"
echo "Wrote mac/Support/AppIcon.icns"
