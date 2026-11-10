#!/bin/bash
# Builds Orbit.app, signs it with the hardened runtime (blocks code injection and
# debugger attach), and installs it to /Applications.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=build/Orbit.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Orbit "$APP/Contents/MacOS/Orbit"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Extension "$APP/Contents/Resources/extension"
# Stamp the extension with a version derived from its contents, so any change to it is a new
# version and the browser's copy can tell it is out of date and reload itself.
EXT_SUM=$(cat Extension/content.js Extension/background.js | cksum | cut -d' ' -f1)
EXT_VERSION="1.$((EXT_SUM / 65536 % 65536)).$((EXT_SUM % 65536))"
sed -i '' "s/\"version\": \"[^\"]*\"/\"version\": \"$EXT_VERSION\"/" "$APP/Contents/Resources/extension/manifest.json"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# Sign with your Apple Development certificate when there is one. macOS ties permissions
# (Full Disk Access, Reminders, Keychain items) to the signature, and an ad-hoc signature
# changes on every build, which silently drops them. A certificate keeps it stable.
IDENTITY="${ORBIT_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)}"
if [ -n "$IDENTITY" ]; then
  echo "Signing as: $IDENTITY"
else
  IDENTITY="-"
  echo "No signing certificate found; using an ad-hoc signature (permissions reset on each build)."
fi
codesign --force --options runtime --entitlements Resources/Orbit.entitlements --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

if [ "${1:-}" = "--install" ]; then
  DEST=/Applications
  [ -w "$DEST" ] || DEST="$HOME/Applications"
  pkill -x Orbit 2>/dev/null || true
  rm -rf "$DEST/Orbit.app"
  cp -R "$APP" "$DEST/"
  echo "Installed to $DEST/Orbit.app"
  open "$DEST/Orbit.app"
fi
