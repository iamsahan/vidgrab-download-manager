#!/usr/bin/env bash
# Builds the Chrome extension into extension/dist (installing pinned dev tools on first run).
set -euo pipefail
cd "$(dirname "$0")/../extension"
[ -d node_modules ] || npm ci
npm run build
