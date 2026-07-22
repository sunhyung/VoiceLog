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

# Ad-hoc signature. This is enough for TCC to prompt, but the identity changes whenever the
# binary changes, so macOS re-asks for permission after a rebuild. Sign with a real Developer
# ID to make the grants stick.
echo "==> Signing (ad-hoc)"
codesign --force --sign - --timestamp=none "$APP"

echo "==> Done: $APP"
echo "    open \"$APP\""
