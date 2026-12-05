#!/usr/bin/env bash
# Builds "Quiet Display Launcher.app" (universal arm64 + x86_64) into build/.
#
#   CODESIGN_IDENTITY  signing identity (default "-" = ad-hoc, for local development only;
#                      use "auto" to pick the first "Developer ID Application" identity)
#   BUILD_NUMBER       CFBundleVersion (default: git commit count)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BUILD="$ROOT/build"
APP="$BUILD/Quiet Display Launcher.app"
VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' app/Shared/Shared.swift)"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
IDENTITY="${CODESIGN_IDENTITY:--}"
if [ "$IDENTITY" = "auto" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
    [ -n "$IDENTITY" ] || { echo "No Developer ID Application identity found" >&2; exit 1; }
fi
MIN_OS=13.0
SWIFTFLAGS=(-O -whole-module-optimization -swift-version 5)

rm -rf "$APP" "$BUILD/obj"
mkdir -p "$BUILD/obj" "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
    echo "==> Compiling helper ($arch)"
    swiftc "${SWIFTFLAGS[@]}" -target "$arch-apple-macos$MIN_OS" \
        app/Shared/*.swift app/Helper/*.swift -o "$BUILD/obj/helper-$arch"
    echo "==> Compiling app ($arch)"
    swiftc "${SWIFTFLAGS[@]}" -parse-as-library -target "$arch-apple-macos$MIN_OS" \
        app/Shared/*.swift app/App/*.swift -o "$BUILD/obj/app-$arch"
done
lipo -create "$BUILD/obj/helper-arm64" "$BUILD/obj/helper-x86_64" -output "$APP/Contents/Helpers/quiet-display-helper"
lipo -create "$BUILD/obj/app-arm64" "$BUILD/obj/app-x86_64" -output "$APP/Contents/MacOS/QuietDisplayLauncher"

sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" app/Resources/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
[ -f app/Resources/AppIcon.icns ] && cp app/Resources/AppIcon.icns "$APP/Contents/Resources/"

SIGN_ARGS=(--force --sign "$IDENTITY")
if [ "$IDENTITY" != "-" ]; then
    SIGN_ARGS+=(--options runtime --timestamp)
fi
echo "==> Signing with: $([ "$IDENTITY" = "-" ] && echo ad-hoc || echo "$IDENTITY" | sed 's/(.*)/(…)/')"
codesign "${SIGN_ARGS[@]}" --identifier com.arthaxllc.QuietDisplayLauncher.helper \
    "$APP/Contents/Helpers/quiet-display-helper"
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --deep --strict "$APP"
echo "==> Built $APP ($VERSION build $BUILD_NUMBER)"
lipo -info "$APP/Contents/MacOS/QuietDisplayLauncher" "$APP/Contents/Helpers/quiet-display-helper"
