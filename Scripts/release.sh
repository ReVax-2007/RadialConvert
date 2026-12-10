#!/bin/bash
# Builds a distributable release: universal (Apple silicon + Intel) app, signed with hardened
# runtime, inside a signed DMG, notarized and stapled when possible, with a SHA-256 checksum.
#
#   Scripts/release.sh [version]      e.g. Scripts/release.sh 0.2.0 (default: Info.plist's version)
#
# Environment:
#   SIGN_IDENTITY    codesign identity to use (default: picked by Scripts/lib/signing.sh)
#   NOTARY_PROFILE   notarytool keychain profile; create once with
#                    xcrun notarytool store-credentials <profile> --apple-id <id> --team-id <team>
#   NOTARY_APPLE_ID, NOTARY_TEAM_ID, NOTARY_PASSWORD
#                    alternative to NOTARY_PROFILE for CI (NOTARY_PASSWORD is an app-specific password)
#   DEVELOPER_DIR    Xcode to build with (default: /Applications/Xcode.app/Contents/Developer);
#                    universal SwiftPM builds need Xcode, not just the Command Line Tools.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=Scripts/lib/signing.sh disable=SC1091
source "$ROOT/Scripts/lib/signing.sh"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[ -d "$DEVELOPER_DIR" ] || { echo "error: Xcode not found at $DEVELOPER_DIR (set DEVELOPER_DIR)" >&2; exit 1; }

PLIST_BUDDY=/usr/libexec/PlistBuddy
VERSION="${1:-$($PLIST_BUDDY -c 'Print :CFBundleShortVersionString' Resources/Info.plist)}"
BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"
OUT="$ROOT/build/release"
APP="$OUT/RadialConvert.app"
DMG="$OUT/RadialConvert-$VERSION.dmg"

echo "==> Testing"
swift test --quiet

echo "==> Building universal binary"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/RadialConvert"
/usr/bin/lipo "$BIN" -verify_arch arm64 x86_64
# The Shortcuts metadata is the same for both architectures; an arm64 build with constant extraction provides it.
swift build -c release --arch arm64 "${INTENTS_FLAGS[@]}"
INTENTS_BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

echo "==> Assembling RadialConvert $VERSION ($BUILD_NUMBER)"
mkdir -p "$OUT"
assemble_app "$BIN" "$APP"
build_intents_metadata "$INTENTS_BIN_DIR" "$APP"
$PLIST_BUDDY -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
$PLIST_BUDDY -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
/usr/bin/plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Signing app"
sign_path "$APP" --app

echo "==> Building DMG"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
/usr/bin/hdiutil create -quiet -volname "RadialConvert $VERSION" -srcfolder "$STAGING" -fs HFS+ -format UDZO "$DMG"
sign_path "$DMG"

echo "==> Notarizing"
NOTARY_ARGS=()
if [ -n "${NOTARY_PROFILE:-}" ]; then
    NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
elif [ -n "${NOTARY_APPLE_ID:-}" ] && [ -n "${NOTARY_TEAM_ID:-}" ] && [ -n "${NOTARY_PASSWORD:-}" ]; then
    NOTARY_ARGS=(--apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD")
fi
if [ "$SIGNING_KIND" = "developer-id" ] && [ ${#NOTARY_ARGS[@]} -gt 0 ]; then
    xcrun notarytool submit "$DMG" "${NOTARY_ARGS[@]}" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
else
    echo "Skipped: notarization needs a Developer ID Application identity and notary credentials."
    echo "         Without it, other Macs will need right-click › Open the first time."
fi

echo "==> Verifying"
/usr/bin/codesign --verify --deep --strict --verbose=1 "$APP"
/usr/bin/hdiutil verify -quiet "$DMG"
if /usr/sbin/spctl --assess --type execute "$APP" 2>/dev/null; then
    echo "Gatekeeper: accepted"
else
    echo "Gatekeeper: not accepted (expected unless notarized with a Developer ID)"
fi
( cd "$OUT" && /usr/bin/shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256" )

echo
echo "Release ready:"
echo "  $DMG"
echo "  $(cat "$DMG.sha256")"
