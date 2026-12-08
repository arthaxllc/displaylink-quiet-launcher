#!/usr/bin/env bash
# Builds, signs (Developer ID + hardened runtime), notarizes and staples the app, then packages
# a notarized, stapled DMG and a ZIP into build/release/.
#
#   CODESIGN_IDENTITY  Developer ID Application identity (or "auto")
#   NOTARY_PROFILE     notarytool keychain profile (xcrun notarytool store-credentials <name> ...)
#   NOTARY_KEYCHAIN    optional keychain path for notarytool (--keychain)
#   OUT_DIR            optional extra directory to copy the verified artifacts into
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"
export CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-auto}"
[ "$CODESIGN_IDENTITY" != "-" ] || { echo "release builds need a Developer ID identity" >&2; exit 1; }

./scripts/build-app.sh
APP="build/Quiet Display Launcher.app"
VERSION="$(defaults read "$ROOT/$APP/Contents/Info" CFBundleShortVersionString)"
REL="build/release"
rm -rf "$REL"; mkdir -p "$REL"
NAME="QuietDisplayLauncher-$VERSION"

echo "==> Notarizing app"
ditto -c -k --keepParent "$APP" "$REL/notarize-app.zip"
xcrun notarytool submit "$REL/notarize-app.zip" --keychain-profile "$NOTARY_PROFILE" ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait
xcrun stapler staple "$APP"
rm "$REL/notarize-app.zip"

echo "==> Building DMG"
STAGE="$REL/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Quiet Display Launcher.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Quiet Display Launcher" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$REL/$NAME.dmg"
rm -rf "$STAGE"
IDENTITY="$CODESIGN_IDENTITY"
if [ "$IDENTITY" = "auto" ]; then
    IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi
codesign --force --sign "$IDENTITY" --timestamp "$REL/$NAME.dmg"
echo "==> Notarizing DMG"
xcrun notarytool submit "$REL/$NAME.dmg" --keychain-profile "$NOTARY_PROFILE" ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait
xcrun stapler staple "$REL/$NAME.dmg"

ditto -c -k --keepParent "$APP" "$REL/$NAME.zip"

echo "==> Verifying"
codesign --verify --deep --strict --verbose=1 "$APP"
spctl --assess --type execute --verbose "$APP"
spctl --assess --type open --context context:primary-signature --verbose "$REL/$NAME.dmg"
xcrun stapler validate "$APP"
xcrun stapler validate "$REL/$NAME.dmg"
(cd "$REL" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > SHA256SUMS)
cat "$REL/SHA256SUMS"
if [ -n "${OUT_DIR:-}" ]; then
    mkdir -p "$OUT_DIR"
    cp "$REL/$NAME.dmg" "$REL/$NAME.zip" "$REL/SHA256SUMS" "$OUT_DIR/"
    echo "==> Copied to $OUT_DIR"
fi
