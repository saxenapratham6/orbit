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
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

codesign --force --options runtime --entitlements Resources/Orbit.entitlements --sign - "$APP"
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
