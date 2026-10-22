#!/usr/bin/env bash
# Builds build/VidGrab-<version>.pkg: a guided macOS installer with welcome, terms, install
# progress and a finish page. Set INSTALLER_SIGN_IDENTITY to a "Developer ID Installer"
# certificate name to sign it; unsigned installers show a warning on other Macs.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
PKG="$ROOT/build/VidGrab-$VERSION.pkg"

"$ROOT/scripts/build-extension.sh"
"$ROOT/scripts/build-app.sh" release

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/Applications" "$WORK/packages"
# ditto without extended attributes, so no "._" metadata files end up in the payload.
ditto --noextattr --noqtn --norsrc "$ROOT/build/VidGrab.app" "$WORK/root/Applications/VidGrab.app"
codesign --verify --strict "$WORK/root/Applications/VidGrab.app"

# Always install to /Applications, even if another copy of VidGrab exists elsewhere.
pkgbuild --quiet --analyze --root "$WORK/root" "$WORK/component.plist"
/usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$WORK/component.plist"

pkgbuild --quiet \
  --root "$WORK/root" \
  --component-plist "$WORK/component.plist" \
  --identifier dev.vidgrab.VidGrab.app \
  --version "$VERSION" \
  --install-location / \
  --scripts "$ROOT/installer/scripts" \
  "$WORK/packages/VidGrab-app.pkg"

sed "s/__VERSION__/$VERSION/g" "$ROOT/installer/Distribution.xml" > "$WORK/Distribution.xml"
SIGN_ARGS=()
if [ -n "${INSTALLER_SIGN_IDENTITY:-}" ]; then
  SIGN_ARGS=(--sign "$INSTALLER_SIGN_IDENTITY")
fi
rm -f "$PKG"
productbuild --quiet \
  --distribution "$WORK/Distribution.xml" \
  --resources "$ROOT/installer/resources" \
  --package-path "$WORK/packages" \
  ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
  "$PKG"

echo "Built $PKG ($(du -h "$PKG" | cut -f1), sha256 $(shasum -a 256 "$PKG" | cut -d' ' -f1))"
