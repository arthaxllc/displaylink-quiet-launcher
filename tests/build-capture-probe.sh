#!/usr/bin/env bash
# Builds tests/build/QDL Capture Probe.app, signed with CODESIGN_IDENTITY (default ad-hoc).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/tests/build/QDL Capture Probe.app"
IDENTITY="${CODESIGN_IDENTITY:--}"
if [ "$IDENTITY" = "auto" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi
rm -rf "$OUT"; mkdir -p "$OUT/Contents/MacOS"
swiftc -O -target arm64-apple-macos13.0 "$ROOT/tests/CaptureProbe/main.swift" -o "$OUT/Contents/MacOS/QDLCaptureProbe"
cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>QDLCaptureProbe</string>
<key>CFBundleIdentifier</key><string>com.arthaxllc.QuietDisplayLauncher.CaptureProbe</string>
<key>CFBundleName</key><string>QDL Capture Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
ARGS=(--force --sign "$IDENTITY")
[ "$IDENTITY" != "-" ] && ARGS+=(--options runtime --timestamp)
codesign "${ARGS[@]}" "$OUT"
echo "$OUT"
