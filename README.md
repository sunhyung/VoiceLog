# VoiceLog

**English** | [한국어](README.ko.md)

A native macOS meeting recorder, transcriber, and speaker diarization app. Everything runs **100% locally on your Mac** — audio never leaves your machine.

## Features

| | |
|---|---|
| **Recording** | Dual-track microphone + system audio (or per-app audio) capture, **dual-track live captions (`[Me]` + `[Remote]`)**, **live muted-mic & silence warnings**, **opt-in prolonged-silence auto-stop & Calendar meeting-end reminder**, **crash recovery** for interrupted recordings, **recurring meeting context carryover** (auto-surfaces open tasks from the previous session), live meeting scratchpad, **Live Mid-Meeting AI Copilot** ("What did I just miss?" / "Summarize so far" / custom Q&A), live timestamp bookmarks (`⌘M`), **opt-in global recording hotkeys** (`⌃⌥R` / `⌃⌥P` / `⌃⌥M`, zero permissions) & **floating mini HUD**, upcoming Calendar event 1-click record card, opt-in video-call start detection & notifications, menu bar quick controls, pause/resume, microphone picker, live 2-channel level meters |
| **Transcription** | 4 selectable on-device engines, 2-stage custom vocabulary (exact replacements + fuzzy matching), non-destructive audio preprocessing, speakerphone echo suppression |
| **Speakers** | Automatic diarization + **local voiceprint library** (enroll speakers once, auto-match across future meetings), **speaker talk-ratio chart & speech coaching insights** (share %, duration, turns, WPM pace, filler words, overlaps, speech density), speaker merging, per-segment reassignment, opt-in macOS Calendar title & 1-click attendee rename suggestions, mid-sentence split detector (see real-world limits below) |
| **Import** | **Apple Voice Memos (`⇧⌘I`, incl. iCloud-synced iPhone memos)** with inline preview, audio/video files, video URLs via `yt-dlp`, automatic watch-folder ingestion |
| **Review & Edit** | **Synchronized dual-track mix mini player** (`Both` / `My Mic` / `Remote` toggle, combined waveform seek bar, **A-B loop playback**, bookmark pins, **Skip Silence**, 1x–2x speed, `←/→` 5s jump), **Focus Reading Mode (`⌃⌘D`)**, **in-transcript Find (`⌘F`, `⌘G`/`⇧⌘G`) & per-speaker filter**, **transcript Undo/Redo (`⌥⌘Z` / `⌥⇧⌘Z`)**, **per-segment audio clip export (`.m4a`) & audio start/end trim** (with timestamp shifting), **color segment highlights** (Key/Decision/Question/Quote) with filter & copy-highlights, clickable AI chapter TOC, **Unified Action Items Dashboard (`⇧⌘T`)** with 1-click **Apple Reminders** export, **Weekly Meeting Analytics & AI Weekly Report (`⇧⌘W`)**, personal meeting memo scratchpad, tags & pinning with sidebar filters, **local Auto-Classification Rules** (keyword → auto-tag / auto-pin / AI prompt), multi-select batch actions (tag, export, `.m4a` compress, delete), inline text editing, segment split/merge, find & replace |
| **Export** | **Non-destructive PII Redaction & Speaker Anonymization Export** (phones, emails, cards/IDs, API keys, custom terms), **1-click Slack (`mrkdwn`) copy & Apple Mail follow-up email draft**, Markdown, Plain Text, SRT, VTT, FCPXML, HTML, JSON, CSV, PDF, Word (`.docx`), Obsidian vault (with tags, memo & bookmarks), **opt-in local Markdown folder auto-sync**, generic webhooks |
| **AI** (Opt-in) | **Enhance My Notes** (expands your scratchpad with transcript context), **10 built-in templates** (1:1, Interview, Sprint Retro, Sales, Tech Design…) with auto-recommendations, clickable AI chapters, summaries, **AI Weekly Status Report**, Q&A, **cross-meeting Q&A (`⇧⌘K`)**, translation, auto-title/auto-summary, clickable `[03:12]` timestamp citations. **Apple Intelligence (on-device, zero-config)**, Ollama, LM Studio, Claude Code CLI, or cloud APIs |
| **MCP Server** | Built-in local stdio MCP v2 server (`voicelog-mcp`) for Claude Code, Claude Desktop, and Cursor — supports tag/pin/speaker/date filtering, **action item read/add/complete**, and **highlights & bookmarks** lookup |
| **macOS Native** | **Spotlight search (`CoreSpotlight`)**, **Apple Shortcuts (`App Intents`)** for Start/Stop Recording, Latest Meeting Summary & Search, **Custom Library Folder & iCloud Drive Sync**, **Storage Management & `.zip` Library Backup/Restore**, optional system-wide hotkey dictation (**with Cohere Transcribe 2 Nano / 2B `clean`/`verbatim` modes on ANE**) |
| **Localization** | Full English & Korean UI + prompts (follows macOS language or switches live in Settings) |

Recording, transcription, and speaker diarization are **completely offline**. AI features are opt-in and stay offline too when using a local model; selecting a cloud provider shows an explicit notice before sending transcripts.

## Core Design: Dual-Track Recording

VoiceLog records your microphone and system audio (remote call participants) into **two separate files**. This single architectural choice drives speaker accuracy:

- Your voice physically cannot appear on the system audio track → **separating "Me" from remote participants requires no model at all.**
- The diarization model only has to solve the much easier problem of telling *remote speakers apart from each other*.
- The microphone track is not diarized by default — running diarization on a single-speaker track frequently splits one person into two. (For in-person meetings sharing one mic, choose **In-Person** mode.)

## Meeting Modes

Pick one mode in the sidebar and VoiceLog configures both capture tracks and diarization automatically:

| Mode | Recorded Tracks | Speaker Diarization |
|---|---|---|
| **Remote Call** | Microphone + System Audio | Track separation identifies "Me"; pyannote separates remote speakers |
| **In-Person** | Microphone only | pyannote separates speakers on the microphone track |
| **Solo Note** | Microphone only | None (fastest) |

Instead of three independent checkboxes (microphone / system audio / room diarization) that allow 8 combinations where 5 silently do the wrong thing — e.g., recording an in-person meeting with remote settings attributes every word to "Me" — a single mode prevents silent misconfiguration.

### Limits of In-Person Meetings

**"Me" cannot be identified automatically.** Without separate physical tracks, the app has no way to know which voice belongs to the person holding the Mac. After transcription finishes, click a speaker name and rename yourself to "Me" — only `speakers[].displayName` in `meta.json` changes.

**Accuracy is also lower.** Overlapping speech and varying distances to a single laptop microphone make diarization harder than clean remote call mixes. See [Real-World Diarization Limits](#real-world-diarization-limits) below for measured numbers.

## Technical Choices

| Area | Choice | Why |
|---|---|---|
| Transcription | Whisper large-v3 · Apple `SpeechAnalyzer` · Parakeet v3 · TinyASR (selectable) | See comparison below |
| Diarization | [FluidAudio](https://github.com/FluidInference/FluidAudio) offline pipeline | pyannote segmentation + WeSpeaker embeddings + VBx clustering on the Neural Engine |
| System Audio | CoreAudio Process Tap (`AudioHardwareCreateProcessTap`) | Captures system audio excluding VoiceLog itself with System Audio Recording permission only (no Screen Recording permission), resilient to Bluetooth HFP sample-rate switches |
| Microphone | `AVAudioEngine` | Input device selection and dedicated local track |

Transcription and diarization run **offline on the complete recording after you stop**, which produces substantially cleaner speaker separation than real-time sliding windows.

### Four Transcription Engines

Each engine has real tradeoffs, so you can choose per workflow in Settings or the sidebar. Every recording stores which engine produced its transcript in `meta.json`.

| | Whisper large-v3 (Default) | Apple `SpeechAnalyzer` | Parakeet v3 | TinyASR |
|---|---|---|---|---|
| Implementation | [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) Core ML | Built into macOS 26 | [FluidAudio](https://github.com/FluidInference/FluidAudio) Core ML | [TinyASR](https://github.com/dkaraush/tinyasr) Rust helper (GPL-3.0) |
| Speed | ~9x real time | ~143x real time | Very fast | ~75–80x real time (4 threads) |
| Extra Download | ~630 MB | Minimal | Moderate | ~30–37 MiB per language pack |
| Strengths | **Accuracy & code-switching** | Instant start, lightweight | Long European-language meetings | Small & fast, good term recognition, 75 languages |
| Korean / CJK | ✅ | ✅ | ❌ **Not supported** | ✅ |

Parakeet v3 targets European languages only — it has no CJK tokens and transliterates Korean phonetically (`안녕하세요 반갑습니다` → `AnjongaSayoPangapsNida`). For Korean/CJK meetings, Whisper large-v3, Apple `SpeechAnalyzer`, and TinyASR are the practical options.

TinyASR is an optional lightweight engine. On the FLEURS Korean test set its CER was 5.27% (382 clips), and on real meeting excerpts it kept terms such as `GitHub`, `CLI`, and `PR` better than Apple. The TinyASR library and its model files are **GPL-3.0-or-later**, so build and distribution must follow that license; the helper binary is built from `Tools/TinyASRRunner` with `Scripts/build-tinyasr-helper.sh` (requires Rust).

Whisper is the default based on real measurements. On **five 60-second excerpts from a real 63.7-minute 7-speaker Korean sprint meeting**, scored across 29 unambiguous domain terms:

| Engine | Domain Terms Correct | Real-Time Speed |
|---|---|---|
| Whisper large-v3 | **23 / 29 (79%)** | 9x |
| Apple `SpeechAnalyzer` | 14 / 29 (48%) | 143x |

Whisper shines especially on **Korean/English code-switching**: where speakers said `"What can be improved"` and `"PR"`, Whisper kept them verbatim while Apple rendered phonetic Hangul (`왓캔비 인프로브도`, `피아을`), and turned `GitHub` → `기톱` and `DB 스키마` → `TV 스키마`. Apple is still competitive on uninterrupted single-speaker speech and runs ~16x faster with no model download.

> **Whisper is not strictly deterministic on every clip.** Repeated filler words can trigger Whisper's repetition-compression fallback, raising temperature and making sampling stochastic. Running the same 60-second clip three times produced slight phrasing variations — so reprocessing can yield minor differences.

Whisper runs the same model family as Python `mlx-whisper` setups, and diarization runs Core ML–converted pyannote, all natively inside a signed `.app` bundle with no Python runtime, `ffmpeg`, or Hugging Face token required. All four engines emit **word-level timestamps** so speaker transitions mid-sentence align accurately with diarization spans.

### Real-World Diarization Limits

Speaker diarization is weaker than speech recognition. Here is what we actually measured on real meetings so there are no surprises:

- **Set the speaker count when you know it.** Left on Auto, the 63.7-minute 7-speaker meeting collapsed into **one speaker** (458 segments detected, all merged into a single cluster). Naming the expected speaker count recovered the conversation. When Auto collapses everything to one speaker, VoiceLog displays a banner above the transcript so you can set the count and reprocess in one click.
- **Speaker count is a hard target.** If the diarizer can only distinguish 6 voices and you ask for 7, it splits the most talkative speaker in two rather than surfacing the quietest one. That is why speaker merging is built in.
- **Expect ~30 mid-sentence speaker handoffs per hour.** Across speaker counts (5/7/9), minimum segment lengths (0.5–3.0s), and library versions, the count stayed between 27 and 36 per hour.

VoiceLog includes dedicated cleanup tools for these exact cases:

| Tool | Purpose |
|---|---|
| **Expected Speakers** | Pins the target cluster count |
| **Merge Speakers** | Combines a mistakenly split speaker into one (via speaker menu) |
| **Reassign Segment** | Assigns a single line to another (or new) speaker |
| **Suspect Transition Walker** | Jumps straight to speaker changes that cut a sentence mid-phrase |
| **Reprocess** | Re-runs transcription and diarization on the preserved audio tracks |

## Requirements

- macOS 26 or later (required by `SpeechAnalyzer` and CoreAudio Process Taps)
- Apple Silicon recommended (models run on the Neural Engine)
- First launch automatically downloads the speech and diarization models

## Install

Download the latest `.dmg` (or `.zip`) from [GitHub Releases](https://github.com/sunhyung/VoiceLog/releases) and drag **VoiceLog.app** into `/Applications`.

> **First-launch note (Gatekeeper):** Because releases are ad-hoc signed without an Apple Developer ID certificate, macOS may block the downloaded app on first launch. Remove the quarantine attribute once in Terminal and open the app:
>
> ```bash
> xattr -cr /Applications/VoiceLog.app
> open /Applications/VoiceLog.app
> ```
>
> Alternatively, allow it via **System Settings › Privacy & Security › Open Anyway**.

## Build & Run

```bash
# Build and launch from the build folder
./Scripts/build-app.sh release
open .build/out/Products/Release/VoiceLog.app

# Or build and install directly to /Applications/VoiceLog.app
./Scripts/build-app.sh release --install
open /Applications/VoiceLog.app
```

The build script compiles both `VoiceLog` and the local MCP helper (`voicelog-mcp`), builds the TinyASR helper when Rust (`cargo`) is available, bundles localizations and SwiftPM resource bundles into `VoiceLog.app`, and signs the app.

Wrapping the executable in a signed `.app` bundle is required because macOS binds Microphone and System Audio Recording permissions to a signed bundle identity and reads TCC usage descriptions from `Info.plist`.

> Run `Scripts/create-signing-identity.sh` once to create a local self-signed certificate (`VoiceLog Local Signing`) so macOS preserves permissions across rebuilds instead of re-prompting. Without it, the script falls back to ad-hoc signing.

### Releases (Automated via GitHub Actions)

Pushing a version tag (`v*`) automatically runs `swift test` on `macos-26`, builds and signs `VoiceLog.app` (with `voicelog-mcp`), packages `.dmg`, `.zip`, and `.sha256` checksums, and publishes a GitHub Release:

```bash
git tag v1.0.0
git push origin v1.0.0
```

- Tags containing a hyphen (e.g. `v1.0.0-beta.1`) are automatically marked as prereleases.
- Without signing secrets, releases are ad-hoc signed. To enable Developer ID signing and Apple notarization automatically, configure `DEVELOPER_ID_CERTIFICATE_P12`, `DEVELOPER_ID_CERTIFICATE_PASSWORD`, `DEVELOPER_ID_IDENTITY`, and optionally `APPLE_ID`, `APPLE_APP_PASSWORD`, `APPLE_TEAM_ID` in repository secrets.

### Permissions

| Permission | Purpose | When Requested |
|---|---|---|
| Microphone | Record your voice | First recording |
| System Audio Recording | Capture remote call audio via CoreAudio Process Tap | First recording |

VoiceLog never reads screen pixels — it uses **System Audio Recording** (`NSAudioCaptureUsageDescription`) only.

## Local MCP Server (`voicelog-mcp`)

VoiceLog bundles a **read-only local stdio MCP server** (`VoiceLog.app/Contents/Helpers/voicelog-mcp`) so AI assistants such as Claude Code, Claude Desktop, and Cursor can search and read your saved recordings, transcripts, and AI notes.

- **Privacy**: Opens no network ports, speaks JSON-RPC 2.0 strictly over local stdin/stdout, and exposes read-only tools only. (Once connected, your external AI client may send retrieved text to its own model.)
- Open **`⌘, → Automation`** inside VoiceLog to copy the exact Claude Code command or MCP JSON snippet for your installed path.

### Register with Claude Code

```bash
claude mcp add voicelog -- "/Applications/VoiceLog.app/Contents/Helpers/voicelog-mcp"
```

### Claude Desktop / Cursor (`mcpServers`)

```json
{
  "mcpServers": {
    "voicelog": {
      "command": "/Applications/VoiceLog.app/Contents/Helpers/voicelog-mcp"
    }
  }
}
```

> Reads `~/Library/Application Support/VoiceLog` by default. Pass `"args": ["--store", "/path/to/VoiceLog"]` to point at a custom store directory.

### Available Tools (6 Read-Only)

| Tool | Description |
|---|---|
| `list_recordings` | List saved recordings newest-first with optional `query`, `tag`, `pinned_only`, and `limit` filters |
| `search_recordings` | Search titles, tags, speakers, transcripts, and AI notes across all meetings and return matching snippets |
| `get_recording` | Get metadata, tags, pin state, speakers, saved AI notes, available translations, and audio file paths |
| `get_transcript` | Read a full transcript in `markdown`, `text`, `json`, `srt`, `vtt`, or `csv` (including saved translations) |
| `get_notes` | Retrieve all saved AI summaries and Q&A notes for a recording |
| `get_recent_summary` | Get a compact digest of the latest N meetings (titles, dates, speakers, latest summary or opening lines) |

## Development

```bash
swift build          # Build core library, macOS app, eval CLI, and MCP server
swift test           # Run all 503 unit tests
```

### `voicelog-eval` — Benchmark on Your Own Audio

Every measurement in this README was produced with `voicelog-eval`. It runs transcription engines side-by-side on the same audio while sharing a single diarization pass so differences come purely from transcription quality:

```bash
swift run voicelog-eval <audio> ko-KR                    # Compare all engines
swift run voicelog-eval <audio> ko-KR --engine apple     # Single engine
swift run voicelog-eval --url "https://..." en-US        # Download & evaluate via yt-dlp
swift run voicelog-eval <audio> en-US --speakers 7 --attribution
```

Accepts any format macOS can decode (`.wav`, `.mp3`, `.m4a`, `.mp4`, `.mov`, etc.). `--attribution` outputs a speaker-attribution report counting mid-sentence speaker transitions. Run `swift run voicelog-eval` with no arguments to see all tuning flags along with empirical notes.

## Storage Format

One recording = one self-contained folder. Copy, back up, or delete folders freely; `meta.json` stores relative track filenames only.

```
~/Library/Application Support/VoiceLog/Recordings/<uuid>/
├── meta.json     Transcript, speakers, tags, notes, metadata
├── mic.wav       Local microphone track (or mic.m4a when compressed)
└── system.wav    System audio track (or system.m4a when compressed)
```

Canonical WAV tracks are **16 kHz · mono · 16-bit PCM** (~230 MB/hour for two tracks), matching the native input rate of Apple Speech and FluidAudio with zero resampling loss. Enabling **Auto-compress audio after transcription (.m4a)** in `⌘, → Recording` converts finished WAV tracks to 32 kbps mono AAC (~28 MB/hour, ~88% space savings) while keeping playback and reprocessing fully intact.

`meta.json` uses ISO 8601 UTC for `createdAt`. Optional fields (`importedFilename`, `isPinned`, `tags`, `notes`, `translations`, `emptyTranscriptReason`, `speakerSeparationNote`) are decoded leniently so recordings created by older builds always remain readable.

```json
{
  "id": "00000000-0000-0000-0000-000000000000",
  "title": "Weekly Sync",
  "createdAt": "2026-07-21T13:00:00Z",
  "duration": 1812.5,
  "localeIdentifier": "en-US",
  "transcriptionEngine": "whisperLargeV3",
  "microphoneTrackFilename": "mic.wav",
  "systemTrackFilename": "system.wav",
  "speakers": [
    { "id": "me", "displayName": "Me", "track": "microphone", "colorIndex": 0 }
  ],
  "segments": [
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "track": "system",
      "speakerID": "system-1",
      "range": { "start": 12.5, "end": 15.2 },
      "text": "Good morning everyone.",
      "isFinal": true
    }
  ]
}
```

## Architecture

```
Sources/VoiceLogCore/
├── Audio/          Capture (Process Tap / AVAudioEngine), echo detection & masking, preprocessing, AAC compression
├── Transcription/  4 transcription engines → word timestamps, 2-stage vocabulary correction
├── Diarization/    FluidAudio speaker spans + word-to-speaker alignment
├── Pipeline/       Orchestration, echo filtering, chronological assembly, diagnosis & attribution audit
├── Import/         File & URL (yt-dlp) import, watch folder scanner
├── Intelligence/   LLM summaries, Q&A, translation, auto-title, clickable timestamp citations (local / CLI / cloud)
├── Localization/   English & Korean localization (`L10n`, `AppLanguage`) + `.strings` resources
├── MCP/            Local read-only MCP JSON-RPC 2.0 server
├── Store/          JSON persistence, 10 export formats (incl. FCPXML), Obsidian & webhook integrations, search/replace
├── Playback/       Playhead-to-transcript synchronization
├── Dictation/      System-wide dictation state machine
└── Models/         Value types

Sources/VoiceLogApp/   SwiftUI app (main window, menu bar quick controls, unified Settings)
Sources/VoiceLogMCP/   Local MCP stdio executable (`voicelog-mcp`)
Sources/VoiceLogEval/  Evaluation & benchmark CLI (`voicelog-eval`)
```

### Keeping Both Tracks Aligned

CoreAudio Process Taps and `AVAudioEngine` start at slightly different instants, and Bluetooth HFP sample-rate switches can introduce brief gaps while the tap rebuilds. `TrackWriter` pads the initial offset and any reconnection gap (>250 ms) with silence so *file time == session time* holds across both tracks for accurate diarization, echo detection, and playback.

### Audio Is Saved Before Post-Processing

When you stop recording, VoiceLog saves the audio tracks and metadata **before** running transcription or diarization. Post-processing can always be retried; your raw recording is irreplaceable.
