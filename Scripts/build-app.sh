#!/usr/bin/env bash
#
# Assembles VoiceLog.app (including the bundled voicelog-mcp helper) from the SwiftPM executables.
#
# A bare SwiftPM binary cannot be granted Microphone or System Audio Recording access: macOS
# attaches TCC permissions to a signed bundle identity, and reads the usage descriptions
# from Info.plist. So the executable has to be wrapped in a real .app and signed.
#
# Usage:
#   Scripts/build-app.sh [debug|release] [--install] [--version X.Y.Z] [--build N] [--sign ID]
#
# Options:
#   debug|release       Build configuration (default: release)
#   --install           Copy the signed bundle into /Applications/VoiceLog.app
#   --version <ver>     Stamp CFBundleShortVersionString (strips any leading 'v')
#   --build <num>       Stamp CFBundleVersion
#   --sign <identity>   Explicit codesign identity (also via CODESIGN_IDENTITY env var)

set -euo pipefail

CONFIG="release"
INSTALL=false
APP_VERSION=""
BUILD_NUMBER=""
SIGN_OVERRIDE="${CODESIGN_IDENTITY:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        debug|release)
            CONFIG="$1"
            shift
            ;;
        --install)
            INSTALL=true
            shift
            ;;
        --version)
            APP_VERSION="${2#v}"
            shift 2
            ;;
        --build)
            BUILD_NUMBER="$2"
            shift 2
            ;;
        --sign)
            SIGN_OVERRIDE="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: Scripts/build-app.sh [debug|release] [--install] [--version X.Y.Z] [--build N] [--sign ID]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            echo "Usage: Scripts/build-app.sh [debug|release] [--install] [--version X.Y.Z] [--build N] [--sign ID]" >&2
            exit 2
            ;;
    esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "==> Building VoiceLog & voicelog-mcp ($CONFIG)"
swift build -c "$CONFIG" --product VoiceLog
swift build -c "$CONFIG" --product voicelog-mcp

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
APP="$BIN_PATH/VoiceLog.app"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

cp "$BIN_PATH/VoiceLog" "$APP/Contents/MacOS/VoiceLog"
cp "$BIN_PATH/voicelog-mcp" "$APP/Contents/Helpers/voicelog-mcp"
chmod +x "$APP/Contents/Helpers/voicelog-mcp"

# TinyASR helper (Rust). Optional: without cargo the app still builds, but the TinyASR engine
# reports that its helper is missing.
if command -v cargo >/dev/null 2>&1 || [[ -x "$HOME/.cargo/bin/cargo" ]]; then
    "$ROOT/Scripts/build-tinyasr-helper.sh"
    cp "$ROOT/Tools/TinyASRRunner/target/release/voicelog-tinyasr" "$APP/Contents/Helpers/voicelog-tinyasr"
    chmod +x "$APP/Contents/Helpers/voicelog-tinyasr"
else
    echo "    warning: cargo not found; bundling without the TinyASR helper" >&2
fi
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
    echo "    bundling AppIcon.icns"
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

if [[ -n "$APP_VERSION" ]]; then
    echo "    stamping version $APP_VERSION"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "$BUILD_NUMBER" ]]; then
    echo "    stamping build $BUILD_NUMBER"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

# Bundle InfoPlist.strings (.lproj) so macOS TCC permission dialogs follow the user's language.
shopt -s nullglob
for lproj in "$ROOT/Resources"/*.lproj; do
    echo "    bundling $(basename "$lproj")"
    cp -R "$lproj" "$APP/Contents/Resources/"
done

# SwiftPM emits dependency resources as sibling .bundle directories. FluidAudio and VoiceLogCore
# ship bundles; without them the app would fail to load models or localizations at runtime.
for bundle in "$BIN_PATH"/*.bundle; do
    echo "    bundling $(basename "$bundle")"
    cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob

# Ensure all bundled files are owner-writable. SwiftPM checkouts mark resource files read-only
# (0444), which causes `xattr -cr /Applications/VoiceLog.app` to fail with EACCES after download.
chmod -R u+w "$APP"

# Remove stale legacy SwiftPM build-path bundles so Spotlight/LaunchServices never open an old copy.
for legacy in \
    "$ROOT/.build/arm64-apple-macosx/debug/VoiceLog.app" \
    "$ROOT/.build/arm64-apple-macosx/release/VoiceLog.app"
do
    if [[ "$legacy" != "$APP" && -d "$legacy" ]]; then
        echo "    removing stale bundle $legacy"
        rm -rf "$legacy"
    fi
done

# macOS remembers Microphone and System Audio grants against the app's signing identity.
# An ad-hoc signature has no identity beyond the hash of the binary, so every rebuild looks like
# a different app. A fixed self-signed certificate keeps the identity constant across rebuilds.
LOCAL_IDENTITY="VoiceLog Local Signing"
SIGN_KEYCHAIN="$HOME/Library/Keychains/voicelog-signing.keychain-db"

RESOLVED_IDENTITY="-"
CODESIGN_EXTRA_ARGS=(--timestamp=none)

if [[ -n "$SIGN_OVERRIDE" ]]; then
    RESOLVED_IDENTITY="$SIGN_OVERRIDE"
    if [[ "$SIGN_OVERRIDE" == *"Developer ID Application"* ]]; then
        CODESIGN_EXTRA_ARGS=(--options runtime --timestamp)
    fi
    echo "==> Signing ($RESOLVED_IDENTITY)"
elif [[ -f "$SIGN_KEYCHAIN" ]] && security find-identity -p codesigning | grep -q "$LOCAL_IDENTITY"; then
    security unlock-keychain -p "" "$SIGN_KEYCHAIN" 2>/dev/null || true
    RESOLVED_IDENTITY="$LOCAL_IDENTITY"
    echo "==> Signing ($LOCAL_IDENTITY)"
else
    echo "==> Signing (ad-hoc — run Scripts/create-signing-identity.sh to stop re-prompting)"
fi

sign_target() {
    local target="$1"
    codesign --force --sign "$RESOLVED_IDENTITY" "${CODESIGN_EXTRA_ARGS[@]}" "$target"
}

sign_target "$APP/Contents/Helpers/voicelog-mcp"
if [[ -f "$APP/Contents/Helpers/voicelog-tinyasr" ]]; then
    sign_target "$APP/Contents/Helpers/voicelog-tinyasr"
fi
sign_target "$APP"

FINAL_APP="$APP"
if [[ "$INSTALL" == true ]]; then
    DEST="/Applications/VoiceLog.app"
    echo "==> Installing to $DEST"
    pkill -f "$DEST/Contents/MacOS/VoiceLog" 2>/dev/null || true
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    FINAL_APP="$DEST"
fi

echo "==> Done: $FINAL_APP"
echo "    open \"$FINAL_APP\""
echo "    MCP: claude mcp add voicelog -- \"$FINAL_APP/Contents/Helpers/voicelog-mcp\""
