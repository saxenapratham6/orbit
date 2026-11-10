#!/bin/bash
# Drives the browser bridge over its real stdin/stdout protocol with a throwaway profile.
# Uses a debug build with a test key and folder, so it never touches your real data or calls an AI.
set -euo pipefail
cd "$(dirname "$0")"
swift build
python3 -I Tests/BridgeHarness/bridge_test.py .build/debug/Orbit
