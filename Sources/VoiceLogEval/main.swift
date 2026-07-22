import Foundation
import VoiceLogCore

// Runs every transcription engine over the same audio file and prints the results side by
// side, so their accuracy can be compared on real material rather than guessed at.
//
//   swift run voicelog-eval path/to/track.wav [ko-KR]

// Whisper can take minutes on a long recording. Without this, Swift block-buffers stdout when
// it is not a terminal and the run looks frozen until it finishes.
setvbuf(stdout, nil, _IONBF, 0)

func usage() -> Never {
    print("usage: voicelog-eval <audio.wav> [locale] [--no-diarization]")
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let positional = arguments.filter { !$0.hasPrefix("--") }
guard let path = positional.first else { usage() }

let localeIdentifier = positional.count > 1 ? positional[1] : "ko-KR"
let skipsDiarization = arguments.contains("--no-diarization")

let fileURL = URL(fileURLWithPath: path)
guard FileManager.default.fileExists(atPath: fileURL.path) else {
    print("✗ 파일을 찾을 수 없습니다: \(fileURL.path)")
    exit(1)
}
let locale = Locale(identifier: localeIdentifier)

func timecode(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    return String(format: "%02d:%02d", total / 60, total % 60)
}

func elapsed(since start: Date) -> String {
    String(format: "%.1f초", Date().timeIntervalSince(start))
}

print("입력: \(fileURL.lastPathComponent)   언어: \(localeIdentifier)")
print(String(repeating: "=", count: 72))

// MARK: - Diarization, run once and shared by both engines

var spans: [DiarizedSpan] = []
if !skipsDiarization {
    let start = Date()
    print("\n▸ 화자분리 (FluidAudio / pyannote)")
    do {
        spans = try await DiarizationEngine().diarize(fileURL: fileURL, speakerIDPrefix: "system")
        let speakers = Set(spans.map(\.speakerID)).sorted()
        print("  \(speakers.count)명 감지 · \(spans.count)개 구간 · \(elapsed(since: start))")
        for span in spans {
            print("  \(timecode(span.range.start))-\(timecode(span.range.end))  \(span.speakerID)")
        }
    } catch {
        print("  ✗ 실패: \(error.localizedDescription)")
    }
}

// MARK: - Each engine over the same audio

for engine in TranscriptionEngine.allCases {
    print("\n" + String(repeating: "-", count: 72))
    print("▸ \(engine.displayName)")

    let transcriber = engine.makeTranscriber()
    let start = Date()

    do {
        try await transcriber.prepare(for: locale)
        let prepared = elapsed(since: start)

        let transcribeStart = Date()
        let words = try await transcriber.transcribe(fileURL: fileURL, locale: locale)
        let took = elapsed(since: transcribeStart)

        print("  모델 준비 \(prepared) · 전사 \(took) · 단어 \(words.count)개")

        let segments = TranscriptMerger.merge(
            words: words, with: spans, track: .system, fallbackSpeakerID: "system-1")
        let combined = TranscriptAssembly.combine([segments], localUserName: "나")

        print("")
        for segment in combined.segments {
            let name =
                combined.speakers.first { $0.id == segment.speakerID }?.displayName
                ?? segment.speakerID
            print("  [\(timecode(segment.range.start))] \(name): \(segment.text)")
        }
    } catch {
        print("  ✗ 실패: \(error.localizedDescription)")
    }
}

print("\n" + String(repeating: "=", count: 72))
