#!/bin/bash
# Regenerates Resources/AppIcon.icns and Extension/icons/* from the logo drawn in OrbitLogo.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat Scripts/make-icons.swift > "$TMP/main.swift"
swiftc -O -target arm64-apple-macos26.0 Sources/Orbit/UI/OrbitLogo.swift "$TMP/main.swift" -o "$TMP/make-icons"
"$TMP/make-icons" "$TMP"
iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns
for px in 16 32 48 128; do cp "$TMP/ext-$px.png" "Extension/icons/icon-$px.png"; done
cp "$TMP/preview.png" Resources/logo.png
[ -n "${1:-}" ] && cp "$TMP/preview.png" "$1"
echo "Icons written."
