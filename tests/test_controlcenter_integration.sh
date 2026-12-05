#!/usr/bin/env bash
set -euo pipefail

TEST_BIN="${1:?usage: test_controlcenter_integration.sh <test_bin>}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

TMP_DIR="$(mktemp -d /tmp/dlql-integration.XXXXXX)"
APP_BUNDLE="$TMP_DIR/TestCaptureProbe.app"
APP_EXEC="$APP_BUNDLE/Contents/MacOS/TestCaptureProbe"

cleanup() {
    if [ -d "$APP_BUNDLE" ]; then
        "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> Running live macOS ControlCenter integration test..."

mkdir -p "$APP_BUNDLE/Contents/MacOS"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>TestCaptureProbe</string>
    <key>CFBundleIdentifier</key>
    <string>com.arthaxllc.displaylink-quiet-launcher.test-probe</string>
    <key>CFBundleName</key>
    <string>TestCaptureProbe</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Compiling temporary LaunchServices-registered SCStream probe..."
swiftc -parse-as-library \
    -framework ScreenCaptureKit \
    -framework CoreMedia \
    -framework CoreVideo \
    "$SCRIPT_DIR/scstream_probe.swift" \
    -o "$APP_EXEC"

codesign --force --sign "-" --identifier "com.arthaxllc.displaylink-quiet-launcher.test-probe" "$APP_BUNDLE"
"$LSREGISTER" -f "$APP_BUNDLE"

OUT_FILE="$TMP_DIR/probe_result.txt"
START_TIME="$(date "+%Y-%m-%d %H:%M:%S")"
echo "==> Launching probe under $(basename "$TEST_BIN") --daemonize (start: $START_TIME)..."

"$TEST_BIN" --daemonize --test-target "$APP_EXEC" "$OUT_FILE"

# Wait for the daemonized probe to complete (~4s capture + startup)
DEADLINE=$((SECONDS + 15))
while [ ! -f "$OUT_FILE" ]; do
    if [ "$SECONDS" -ge "$DEADLINE" ]; then
        echo "FAIL: timed out waiting for probe output at $OUT_FILE" >&2
        exit 1
    fi
    sleep 0.25
done

PROBE_OUT="$(cat "$OUT_FILE")"
echo "$PROBE_OUT"

FRAMES="$(echo "$PROBE_OUT" | sed -n 's/^CAPTURED_FRAMES=\([0-9][0-9]*\)$/\1/p')"
if [ -z "$FRAMES" ] || [ "$FRAMES" -lt 1 ]; then
    echo "FAIL: expected at least 1 captured frame, got '${FRAMES:-0}'" >&2
    exit 1
fi
echo "PASS: captured $FRAMES live ScreenCaptureKit frames"

# Allow unified log buffer a moment to flush
sleep 1

echo "==> Inspecting ControlCenter unified logs since $START_TIME..."
LOG_MATCH="$(/usr/bin/log show --start "$START_TIME" --style compact \
    --predicate 'process == "ControlCenter" AND eventMessage CONTAINS "displaylink-quiet-launcher-test"' \
    --info 2>/dev/null || true)"

echo "$LOG_MATCH"

if ! echo "$LOG_MATCH" | grep -q "Unable to get localized name for displaylink-quiet-launcher-test"; then
    echo "FAIL: did not find expected ControlCenter 'Unable to get localized name for displaylink-quiet-launcher-test' log entry" >&2
    exit 1
fi

if ! echo "$LOG_MATCH" | grep -q "\-10814"; then
    echo "FAIL: did not find expected OSStatus -10814 (kLSApplicationNotFoundErr) in ControlCenter log" >&2
    exit 1
fi

echo "PASS: ControlCenter logged OSStatus -10814 for displaylink-quiet-launcher-test (giant purple pill suppressed)"
echo "==> Live ControlCenter integration test passed."
