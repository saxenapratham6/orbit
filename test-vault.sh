#!/bin/bash
# Runs the vault crypto/tamper tests against real Secure Enclave keys in a throwaway folder.
# (Test mode creates keys without the Touch ID requirement so it can run unattended.)
set -euo pipefail
cd "$(dirname "$0")"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -m 700 "$TMP/vault"
swiftc -D DEBUG -O -target arm64-apple-macos26.0 Sources/Orbit/Vault/VaultCore.swift Sources/Orbit/Vault/Hardening.swift \
  Tests/VaultHarness/main.swift -o "$TMP/vault-tests"
ORBIT_TEST_DIR="$TMP/vault" "$TMP/vault-tests"
