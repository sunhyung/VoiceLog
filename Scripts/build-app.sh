#!/usr/bin/env bash
#
# Assembles VoiceLog.app (including the bundled voicelog-mcp helper) from the SwiftPM executables.
#
# A bare SwiftPM binary cannot be granted Microphone or System Audio Recording access: macOS
# attaches TCC permissions to a signed bundle identity, and reads the usage descriptions
# from Info.plist. So the executable has to be wrapped in a real .app and signed.
#
# Usage:
#   Scripts/build-app.sh [debug|release] [--install]
#
# Options:
#   debug|release   Build configuration (default: release)
#   --install       Copy the signed bundle into /Applications/VoiceLog.app

set -euo pipefail

CONFIG="release"
INSTALL=false

for arg in "$@"; do
    case "$arg" in
        debug|release)
            CONFIG="$arg"
            ;;
        --install)
            INSTALL=true
            ;;
        -h|--help)
            echo "Usage: Scripts/build-app.sh [debug|release] [--install]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            echo "Usage: Scripts/build-app.sh [debug|release] [--install]" >&2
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
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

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
SIGN_IDENTITY="VoiceLog Local Signing"
SIGN_KEYCHAIN="$HOME/Library/Keychains/voicelog-signing.keychain-db"

sign_target() {
    local target="$1"
    if [[ -f "$SIGN_KEYCHAIN" ]] && security find-identity -p codesigning | grep -q "$SIGN_IDENTITY"
    then
        security unlock-keychain -p "" "$SIGN_KEYCHAIN" 2>/dev/null || true
        codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$target"
    else
        codesign --force --sign - --timestamp=none "$target"
    fi
}

if [[ -f "$SIGN_KEYCHAIN" ]] && security find-identity -p codesigning | grep -q "$SIGN_IDENTITY"
then
    echo "==> Signing ($SIGN_IDENTITY)"
else
    echo "==> Signing (ad-hoc — run Scripts/create-signing-identity.sh to stop re-prompting)"
fi

sign_target "$APP/Contents/Helpers/voicelog-mcp"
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
