# TinyASR runner

Helper binary for VoiceLog's TinyASR transcription engine.

- `vendor/tinyasr/` is TinyASR 0.1.0, pinned to upstream commit
  `39021c5372df3d311c9968583c60331e03ab097b` (https://github.com/dkaraush/tinyasr).
- License: **GPL-3.0-or-later** (see `vendor/tinyasr/LICENSE`). The helper and the TinyASR
  model files it downloads are GPL-licensed; VoiceLog itself is MIT.
- Build: `Scripts/build-tinyasr-helper.sh` (requires `cargo`).
- The app bundles the binary at `VoiceLog.app/Contents/Helpers/voicelog-tinyasr`.
- Models are downloaded on demand into
  `~/Library/Application Support/VoiceLog/TinyASR/` from the pinned upstream commit.
