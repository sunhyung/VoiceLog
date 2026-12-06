#!/usr/bin/env bash
#
# Packages a built VoiceLog.app into release archives (.dmg, .zip, and .sha256) inside dist/.
#
# Usage:
#   Scripts/package-release.sh [--app /path/to/VoiceLog.app] [--version X.Y.Z] [--out dist]

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH=""
VERSION=""
OUT_DIR="$ROOT/dist"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            APP_PATH="$2"
            shift 2
            ;;
        --version)
            VERSION="${2#v}"
            shift 2
            ;;
        --out)
            OUT_DIR="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: Scripts/package-release.sh [--app /path/to/VoiceLog.app] [--version X.Y.Z] [--out dist]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [[ -z "$APP_PATH" ]]; then
    BIN_PATH="$(swift build -c release --show-bin-path)"
    APP_PATH="$BIN_PATH/VoiceLog.app"
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "Error: VoiceLog.app not found at $APP_PATH" >&2
    exit 1
fi

if [[ -z "$VERSION" ]]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
fi

ARCH="$(uname -m)"
BASE_NAME="VoiceLog-${VERSION}-${ARCH}"
DMG_PATH="$OUT_DIR/${BASE_NAME}.dmg"
ZIP_PATH="$OUT_DIR/${BASE_NAME}.zip"
SHA_PATH="$OUT_DIR/${BASE_NAME}.sha256"

mkdir -p "$OUT_DIR"
rm -f "$DMG_PATH" "$ZIP_PATH" "$SHA_PATH"

echo "==> Packaging $BASE_NAME"

# 1. ZIP archive (preserves macOS bundle metadata and symlinks)
echo "    creating $(basename "$ZIP_PATH")"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

# 2. Drag-and-drop DMG (VoiceLog.app + /Applications symlink)
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP_PATH" "$STAGING/VoiceLog.app"
ln -s /Applications "$STAGING/Applications"

echo "    creating $(basename "$DMG_PATH")"
hdiutil create \
    -volname "VoiceLog ${VERSION}" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

# 3. SHA-256 checksums
echo "    writing $(basename "$SHA_PATH")"
(
    cd "$OUT_DIR"
    shasum -a 256 "$(basename "$DMG_PATH")" "$(basename "$ZIP_PATH")" > "$(basename "$SHA_PATH")"
)

echo "==> Release artifacts ready in $OUT_DIR:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$SHA_PATH"
