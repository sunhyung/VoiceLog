#!/usr/bin/env bash
#
# Builds the TinyASR bridge binary used by the TinyASR transcription engine.
#
# Usage:
#   Scripts/build-tinyasr-helper.sh [--copy-to-bin <dir>]
#
# Requires a Rust toolchain (cargo). The TinyASR library source is vendored under
# Tools/TinyASRRunner/vendor/tinyasr, so no network access is needed to build.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COPY_TO=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --copy-to-bin)
            COPY_TO="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: Scripts/build-tinyasr-helper.sh [--copy-to-bin <dir>]"
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if ! command -v cargo >/dev/null 2>&1; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "Error: cargo not found. Install Rust from https://rustup.rs to build the TinyASR engine." >&2
    exit 1
fi

echo "==> Building voicelog-tinyasr (release)"
cargo build --release --manifest-path "$ROOT/Tools/TinyASRRunner/Cargo.toml"

BIN="$ROOT/Tools/TinyASRRunner/target/release/voicelog-tinyasr"
if [[ -n "$COPY_TO" ]]; then
    mkdir -p "$COPY_TO"
    cp "$BIN" "$COPY_TO/voicelog-tinyasr"
    chmod +x "$COPY_TO/voicelog-tinyasr"
    BIN="$COPY_TO/voicelog-tinyasr"
fi
echo "    $BIN"
