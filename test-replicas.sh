#!/bin/bash
# Serves the replica application forms (Tests/Replicas) against a debug build with a throwaway
# profile. Open the printed URL in a browser: it fills every form and scores each field.
set -euo pipefail
cd "$(dirname "$0")"
swift build
exec python3 -I Tests/Replicas/serve.py "$PWD/.build/debug/Orbit" "${1:-8765}"
