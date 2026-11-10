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
