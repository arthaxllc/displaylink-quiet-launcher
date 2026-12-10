#!/usr/bin/env bash
# Builds and runs the non-interactive self-test. Needs a Team-signed identity in
# CODESIGN_IDENTITY to test acceptance of signed apps (ad-hoc/unsigned rejection always runs).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="$ROOT/tests/build"; mkdir -p "$B"
IDENTITY="${CODESIGN_IDENTITY:--}"
SRC=("$ROOT"/app/Shared/*.swift)
for f in "$ROOT"/app/Helper/*.swift; do [ "$(basename "$f")" = main.swift ] || SRC+=("$f"); done
swiftc -O "${SRC[@]}" "$ROOT/tests/selftest/main.swift" -o "$B/selftest"
codesign --force --sign "$IDENTITY" -i com.arthaxllc.QuietDisplayLauncher.selftest "$B/selftest" 2>/dev/null
ARGS=()
if [ "$IDENTITY" != "-" ]; then
    SIGNED="$(CODESIGN_IDENTITY="$IDENTITY" "$ROOT/tests/build-capture-probe.sh" | tail -1)"
    rm -rf "$B/Adhoc.app" "$B/Unsigned.app"
    cp -R "$SIGNED" "$B/Adhoc.app"; codesign --force --sign - "$B/Adhoc.app"
    cp -R "$SIGNED" "$B/Unsigned.app"; codesign --remove-signature "$B/Unsigned.app/Contents/MacOS/QDLCaptureProbe"
    rm -rf "$B/Unsigned.app/Contents/_CodeSignature"
    ARGS=("$SIGNED" "$B/Adhoc.app" "$B/Unsigned.app")
fi
"$B/selftest" ${ARGS[@]+"${ARGS[@]}"}
