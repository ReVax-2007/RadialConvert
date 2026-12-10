#!/bin/bash
# Fast local build for development: this Mac's architecture, signed, in build/RadialConvert.app.
# For a distributable universal DMG, use Scripts/release.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=Scripts/lib/signing.sh disable=SC1091
source "$ROOT/Scripts/lib/signing.sh"

# Xcode's toolchain, when installed, also provides the Shortcuts metadata processor.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
swift build -c release "${INTENTS_FLAGS[@]}"
APP="$ROOT/build/RadialConvert.app"
if /usr/bin/pgrep -x RadialConvert >/dev/null 2>&1; then
    /usr/bin/killall RadialConvert || true
fi
assemble_app .build/release/RadialConvert "$APP"
build_intents_metadata "$(swift build -c release --show-bin-path)" "$APP"
sign_path "$APP" --app
echo "Created $APP"
