#!/usr/bin/env bash
#
# Assembles VoiceLog.app from the SwiftPM executable.
#
# A bare SwiftPM binary cannot be granted Microphone or Screen Recording access: macOS
# attaches TCC permissions to a signed bundle identity, and reads the usage descriptions
# from Info.plist. So the executable has to be wrapped in a real .app and signed.
#
# Usage: Scripts/build-app.sh [debug|release]

set -euo pipefail

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "==> Building VoiceLog ($CONFIG)"
swift build -c "$CONFIG" --product VoiceLog

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
APP="$BIN_PATH/VoiceLog.app"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_PATH/VoiceLog" "$APP/Contents/MacOS/VoiceLog"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# SwiftPM emits dependency resources as sibling .bundle directories. FluidAudio ships one;
# without it the app would fail to load model resources at runtime.
shopt -s nullglob
for bundle in "$BIN_PATH"/*.bundle; do
    echo "    bundling $(basename "$bundle")"
    cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob

# macOS remembers Microphone and Screen Recording grants against the app's signing identity.
# An ad-hoc signature has no identity beyond the hash of the binary, so every rebuild looks like
# a different app: the grant stops applying, and because a TCC record already exists the system
# denies the capture rather than asking again. The symptom is a permission the user is certain
# they granted, refused anyway.
#
# A fixed self-signed certificate keeps the identity constant across rebuilds, so the grant is
# given once. Scripts/create-signing-identity.sh makes it; without it this falls back to ad-hoc,
# which still builds and runs but brings the re-prompting back.
SIGN_IDENTITY="VoiceLog Local Signing"
SIGN_KEYCHAIN="$HOME/Library/Keychains/voicelog-signing.keychain-db"

if [[ -f "$SIGN_KEYCHAIN" ]] && security find-identity -p codesigning | grep -q "$SIGN_IDENTITY"
then
    # Unlocked here because the keychain relocks on reboot, and a locked one makes codesign put
    # up a password dialog — exactly what this arrangement exists to avoid.
    security unlock-keychain -p "" "$SIGN_KEYCHAIN" 2>/dev/null || true
    echo "==> Signing ($SIGN_IDENTITY)"
    codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$APP"
else
    echo "==> Signing (ad-hoc — run Scripts/create-signing-identity.sh to stop re-prompting)"
    codesign --force --sign - --timestamp=none "$APP"
fi

echo "==> Done: $APP"
echo "    open \"$APP\""
