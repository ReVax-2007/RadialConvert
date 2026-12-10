# Shared code signing for the packaging scripts. Source this file, then call sign_path.
#
# macOS ties the Accessibility grant to the app's designated requirement. An ad-hoc signature
# changes with every build and silently revokes the grant, so a stable identity is used whenever
# one exists: $SIGN_IDENTITY if set, else the first valid Developer ID Application or Apple
# Development identity, else a local self-signed "RadialConvert" certificate (which needn't be
# trusted: the requirement is pinned to the certificate itself).

ROOT="${ROOT:?ROOT must be set before sourcing signing.sh}"
ENTITLEMENTS="$ROOT/Resources/RadialConvert.entitlements"

resolve_signing_identity() {
    SIGNING_IDENTITY="${SIGN_IDENTITY:-}"
    SIGNING_NAME="${SIGN_IDENTITY:-}"
    if [ -z "$SIGNING_IDENTITY" ]; then
        local valid all pattern line
        valid="$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null || true)"
        for pattern in "Developer ID Application" "Apple Development"; do
            line="$(printf '%s\n' "$valid" | /usr/bin/grep -F "$pattern" | /usr/bin/head -1 || true)"
            [ -n "$line" ] && break
        done
        if [ -z "$line" ]; then
            all="$(/usr/bin/security find-identity -p codesigning 2>/dev/null || true)"
            line="$(printf '%s\n' "$all" | /usr/bin/grep -F '"RadialConvert"' | /usr/bin/head -1 || true)"
        fi
        if [ -n "$line" ]; then
            SIGNING_IDENTITY="$(printf '%s\n' "$line" | /usr/bin/awk '{ print $2 }')"
            SIGNING_NAME="$(printf '%s\n' "$line" | /usr/bin/sed -E 's/^[^"]*"([^"]*)".*$/\1/')"
        fi
    fi
    case "$SIGNING_NAME" in
        "Developer ID Application"*) SIGNING_KIND="developer-id" ;;
        "") SIGNING_KIND="ad-hoc" ;;
        *) SIGNING_KIND="local" ;;
    esac
}

# sign_path <path> [--app]: signs an app bundle (with hardened runtime and entitlements) or a disk image.
sign_path() {
    local target="$1" kind="${2:-}"
    resolve_signing_identity
    if [ "$SIGNING_KIND" = "ad-hoc" ]; then
        /usr/bin/codesign --force --sign - "$target"
        echo "warning: no signing identity found, so $(basename "$target") is ad-hoc signed. macOS will drop" >&2
        echo "         Accessibility access after each rebuild. Create a code-signing certificate named" >&2
        echo "         \"RadialConvert\" (Keychain Access › Certificate Assistant › Create a Certificate)." >&2
        return
    fi
    # A secure timestamp is required for notarization, and only Apple-issued identities get one.
    local timestamp="--timestamp=none"
    [ "$SIGNING_KIND" = "developer-id" ] && timestamp="--timestamp"
    if [ "$kind" = "--app" ]; then
        /usr/bin/codesign --force --options runtime "$timestamp" --entitlements "$ENTITLEMENTS" --sign "$SIGNING_IDENTITY" "$target"
    else
        /usr/bin/codesign --force "$timestamp" --sign "$SIGNING_IDENTITY" "$target"
    fi
    /usr/bin/codesign --verify --strict "$target"
    echo "Signed $(basename "$target") with \"$SIGNING_NAME\"."
}

# Shortcuts app actions (App Intents) need metadata that Xcode normally generates. These compiler flags make
# swift build write the constant values it's made from; build_intents_metadata then runs Xcode's processor.
# shellcheck disable=SC2034 # used by the scripts that source this file
INTENTS_FLAGS=(-Xswiftc -emit-const-values
               -Xswiftc -Xfrontend -Xswiftc -const-gather-protocols-file
               -Xswiftc -Xfrontend -Xswiftc "$ROOT/Scripts/lib/app-intents-protocols.json")

# build_intents_metadata <swift build bin dir> <app path>: adds Metadata.appintents to the bundle, so
# RadialConvert's actions appear in the Shortcuts app. Skipped with a warning when Xcode's tools are missing.
build_intents_metadata() {
    local bin_dir="$1" app="$2"
    local processor work sdk xcode_version
    if ! processor="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)"; then
        echo "warning: Xcode's appintentsmetadataprocessor not found; Shortcuts actions won't be listed." >&2
        return 0
    fi
    work="$(mktemp -d)"
    find "$bin_dir/RadialConvert.build" -name '*.swiftconstvalues' > "$work/consts.txt"
    find "$ROOT/Sources/RadialConvert" -name '*.swift' > "$work/sources.txt"
    sdk="$(xcrun --sdk macosx --show-sdk-path)"
    xcode_version="$(xcodebuild -version | awk '/Build version/ {print $3}')"
    "$processor" --output "$work" --toolchain-dir "$(dirname "$(dirname "$(dirname "$processor")")")" \
        --module-name RadialConvert --sdk-root "$sdk" --xcode-version "$xcode_version" --platform-family macOS \
        --deployment-target 26.0 --target-triple arm64-apple-macos26.0 \
        --source-file-list "$work/sources.txt" --swift-const-vals-list "$work/consts.txt" --quiet-warnings >/dev/null
    rm -rf "$app/Contents/Resources/Metadata.appintents"
    cp -R "$work/Metadata.appintents" "$app/Contents/Resources/"
    rm -rf "$work"
    echo "Added Shortcuts actions metadata."
}

# assemble_app <binary> <app path>: lays out the bundle from the built executable and Resources/.
assemble_app() {
    local binary="$1" app="$2"
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$binary" "$app/Contents/MacOS/RadialConvert"
    cp "$ROOT/Resources/Info.plist" "$app/Contents/Info.plist"
    cp "$ROOT/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
    printf 'APPL????' > "$app/Contents/PkgInfo"
}
