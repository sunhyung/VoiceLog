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
    print(
        """
        usage: voicelog-eval <audio.wav> [locale] [--no-diarization] [--in-person]
                             [--engine apple|whisperLargeV3|parakeetV3]

          (default)     compare every transcription engine on the same audio
          --in-person   run the file through MeetingProcessor as a shared-room
                        microphone track, exactly as the app does for a
                        face-to-face meeting
          --engine      use only this engine. Without it the comparison runs
                        them all, and --in-person uses the app's default.
                        Worth narrowing when the question is about one engine:
                        the others cost minutes and a model download each.
          --vocabulary  comma-separated names and jargon to bias recognition
                        toward, e.g. --vocabulary "온보딩,서준혁". Run the same
                        audio with and without it to see what it changes.
        """)
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let positional = arguments.filter { !$0.hasPrefix("--") }
guard let path = positional.first else { usage() }

let localeIdentifier = positional.count > 1 ? positional[1] : "ko-KR"
let skipsDiarization = arguments.contains("--no-diarization")
let inPersonMode = arguments.contains("--in-person")

/// Terms from `--vocabulary`, comma-separated. Empty when the flag is absent.
///
/// Present so the effect of a glossary can be measured rather than asserted: run the same audio
/// with it and without it, and compare the two transcripts.
let vocabulary: Vocabulary = {
    guard let index = arguments.firstIndex(of: "--vocabulary"), index + 1 < arguments.count else {
        return Vocabulary()
    }
    return Vocabulary(terms: arguments[index + 1].components(separatedBy: ","))
}()

/// Speaker count from `--speakers`, or `nil` to let the clusterer decide for itself.
let expectedSpeakers: Int? = {
    guard let index = arguments.firstIndex(of: "--speakers"), index + 1 < arguments.count else {
        return nil
    }
    return Int(arguments[index + 1])
}()

/// Speaker range from `--min-speakers` / `--max-speakers`.
func intFlag(_ name: String) -> Int? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
        return nil
    }
    return Int(arguments[index + 1])
}
let minSpeakers = intFlag("--min-speakers")
let maxSpeakers = intFlag("--max-speakers")

func doubleFlag(_ name: String) -> Double? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
        return nil
    }
    return Double(arguments[index + 1])
}
/// Embedding and VBx knobs, for sweeping against a recording whose speakers are known.
let minSegmentDuration = doubleFlag("--min-seg")
let warmStartFa = doubleFlag("--fa")
let warmStartFb = doubleFlag("--fb")

/// Clustering distance from `--diar-threshold`, or `nil` for the library's default.
let diarizationThreshold: Double? = {
    guard let index = arguments.firstIndex(of: "--diar-threshold"),
        index + 1 < arguments.count
    else { return nil }
    return Double(arguments[index + 1])
}()

/// The engine named by `--engine`, or `nil` to use every one of them.
let selectedEngine: TranscriptionEngine? = {
    guard let index = arguments.firstIndex(of: "--engine") else { return nil }
    guard index + 1 < arguments.count,
        let engine = TranscriptionEngine(rawValue: arguments[index + 1])
    else {
        let names = TranscriptionEngine.allCases.map(\.rawValue).joined(separator: ", ")
        print("✗ --engine 뒤에는 다음 중 하나가 와야 합니다: \(names)")
        exit(2)
    }
    return engine
}()

let inputURL = URL(fileURLWithPath: path)
guard FileManager.default.fileExists(atPath: inputURL.path) else {
    print("✗ 파일을 찾을 수 없습니다: \(inputURL.path)")
    exit(1)
}
let locale = Locale(identifier: localeIdentifier)

/// Anything that is not already a canonical 16 kHz mono WAV is decoded first, so the CLI
/// accepts whatever a user would drop on the app: mp3, m4a, mp4, mov, and the rest.
func canonicalTrack(for url: URL) async -> URL {
    if url.pathExtension.lowercased() == "wav" { return url }

    let destination = FileManager.default.temporaryDirectory
        .appendingPathComponent("voicelog-import-\(UUID().uuidString).wav")
    print("\n▸ 가져오기 (\(url.pathExtension.lowercased()) → 16kHz mono WAV)")
    do {
        let start = Date()
        let duration = try await MediaImporter.convertToCanonicalTrack(
            from: url, to: destination)
        print(
            "  \(String(format: "%.1f", duration))초 변환 완료 · \(String(format: "%.1f", Date().timeIntervalSince(start)))초 소요"
        )
        return destination
    } catch {
        print("  ✗ 실패: \(error.localizedDescription)")
        exit(1)
    }
}

let fileURL = await canonicalTrack(for: inputURL)

func timecode(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    return String(format: "%02d:%02d", total / 60, total % 60)
}

func elapsed(since start: Date) -> String {
    String(format: "%.1f초", Date().timeIntervalSince(start))
}

print("입력: \(inputURL.lastPathComponent)   언어: \(localeIdentifier)")
print(String(repeating: "=", count: 72))

// MARK: - In-person path

// Drives the real MeetingProcessor rather than calling the engines directly, so what is
// exercised here is exactly what the app runs for a face-to-face meeting: one microphone
// track, no system track, diarization applied to the microphone.
if inPersonMode {
    let mode = MeetingMode.inPerson
    print("\n▸ 회의 유형: \(mode.displayName)")
    print("  마이크 \(mode.capturesMicrophone) · 시스템오디오 \(mode.capturesSystemAudio)")
    print("  마이크 화자분리 \(mode.diarizesMicrophoneTrack) · \"나\" 자동식별 \(mode.identifiesLocalUserAutomatically)")

    let capture = CaptureResult(
        microphoneTrackURL: fileURL, systemTrackURL: nil, duration: 0)
    // Defaults to what a fresh install of the app uses, so "exactly as the app does" holds
    // without an --engine flag, while still allowing a single engine to be examined.
    let engine = selectedEngine ?? .whisperLargeV3
    print("  전사 엔진: \(engine.displayName)")
    if !vocabulary.isEmpty {
        print("  사용자 사전: \(vocabulary.phrases.joined(separator: ", "))")
    }
    if let expectedSpeakers { print("  참석자 수: \(expectedSpeakers)명") }
    let processor = MeetingProcessor(
        engine: engine, diarizesMicrophoneTrack: mode.diarizesMicrophoneTrack,
        vocabulary: vocabulary, expectedSpeakers: expectedSpeakers)

    let start = Date()
    do {
        let output = try await processor.process(capture: capture, locale: locale) { progress in
            print("  \(progress.stage.rawValue) \(Int(progress.fraction * 100))%")
        }

        print("\n  화자 \(output.speakers.count)명 · 발화 \(output.segments.count)개 · \(elapsed(since: start))")
        print("")
        for segment in output.segments {
            let name =
                output.speakers.first { $0.id == segment.speakerID }?.displayName
                ?? segment.speakerID
            print("  [\(timecode(segment.range.start))] \(name): \(segment.text)")
        }

        print("\n  화자 목록 (전사 후 이름 변경 대상):")
        for speaker in output.speakers {
            print("    id=\(speaker.id)  이름=\(speaker.displayName)  트랙=\(speaker.track.rawValue)")
        }
    } catch {
        print("  ✗ 실패: \(error.localizedDescription)")
    }

    print("\n" + String(repeating: "=", count: 72))
    exit(0)
}

// MARK: - Diarization, run once and shared by both engines

var spans: [DiarizedSpan] = []
if !skipsDiarization {
    let start = Date()
    print("\n▸ 화자분리 (FluidAudio / pyannote)")
    do {
        spans = try await DiarizationEngine(
            expectedSpeakers: expectedSpeakers,
            minSpeakers: minSpeakers,
            maxSpeakers: maxSpeakers,
            clusteringThreshold: diarizationThreshold,
            minSegmentDuration: minSegmentDuration,
            warmStartFa: warmStartFa,
            warmStartFb: warmStartFb
        ).diarize(fileURL: fileURL, speakerIDPrefix: "system")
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

// Named rather than written inline in the `for`. As
//
//     for engine in selectedEngine.map({ [$0] }) ?? TranscriptionEngine.allCases
//
// the loop ran zero times whenever `--engine` was given — the comparison printed its header,
// its footer, and nothing in between. Binding it first fixes it. The same expression evaluates
// correctly in isolation, so this is recorded as the observation it is rather than explained.
let enginesToRun = selectedEngine.map { [$0] } ?? TranscriptionEngine.allCases

for engine in enginesToRun {
    print("\n" + String(repeating: "-", count: 72))
    print("▸ \(engine.displayName)")

    let transcriber = engine.makeTranscriber()
    let start = Date()

    do {
        try await transcriber.prepare(for: locale)
        let prepared = elapsed(since: start)

        let transcribeStart = Date()
        let words = VocabularyCorrection.apply(
            try await transcriber.transcribe(fileURL: fileURL, locale: locale),
            vocabulary: vocabulary)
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
