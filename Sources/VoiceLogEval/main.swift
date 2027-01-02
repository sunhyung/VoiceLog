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
                             [--engine apple|whisperLargeV3|parakeetV3|tinyasr|cohere2Nano|cohere2|cohere]
                             [--cohere-mode clean|verbatim] [--cohere-auto-lang]
               voicelog-eval --url <링크> [locale] [나머지 플래그 동일]

          --url         파일 대신 yt-dlp 로 링크에서 받아 그대로 처리한다. 앱의
                        「링크에서 가져오기」와 같은 코드 경로라, 클릭 없이
                        확인할 수 있는 유일한 방법이다. yt-dlp 가 있어야 한다
                        (brew install yt-dlp). --url 을 쓰면 파일 인자가 없으므로
                        locale 이 첫 번째 위치 인자가 된다.

          (default)     compare Whisper, Apple, and Parakeet on the same audio
          --in-person   run the file through MeetingProcessor as a shared-room
                        microphone track, exactly as the app does for a
                        face-to-face meeting
          --engine      use only this engine. Supports `apple`, `whisperLargeV3`,
                        `parakeetV3`, `tinyasr`, `cohere2Nano` (~505 MB), `cohere2` (~4 GB FP16),
                        or `cohere` (both Cohere 2 variants).
          --cohere-mode Cohere Transcribe 2 출력 스타일 (`verbatim` 기본값, 또는 `clean`).
          --cohere-auto-lang
                        Cohere Transcribe 2 언어 힌트를 생략하고 자동 언어 감지(<|unklang|>) 사용.
          --attribution 전사문 대신 화자 배정 리포트를 낸다. 문장을 자르고 지나간
                        화자 전환을 세고 그 자리를 보여준다. 설정을 바꿔 가며
                        비교할 때, 그리고 라이브러리를 올린 뒤 실제로 좋아졌는지
                        확인할 때 쓴다.
          --vocabulary  comma-separated names and jargon to bias recognition
                        toward, e.g. --vocabulary "온보딩,서준혁". Run the same
                        audio with and without it to see what it changes.

        화자분리 손잡이 (FluidAudio 0.18.6+ / #802 오프라인 파이프라인 기준):

          --speakers N        참석자 수를 고정한다.
          --min-speakers N    화자 수 하한 (0.18.6+에서 정상 적용).
          --max-speakers N    화자 수 상한 (0.18.6+에서 정상 적용).
          --diar-threshold X  유클리드 거리 덴드로그램 컷 (#802 이후).
                              클수록 더 많이 병합되어 화자 수가 줄어든다.
                              비워두면 FluidAudio 기본값을 사용한다.
          --min-seg X         임베딩에 쓸 최소 구간 길이.
          --fa X / --fb X     VBx warm-start. 실제로 VBx까지 전달된다.
        """)
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())

/// Flags that consume the argument after them.
///
/// Needed because positional arguments used to be "anything not starting with --", which
/// quietly swallowed flag values: `voicelog-eval track.wav --engine whisperLargeV3` took
/// `whisperLargeV3` as the locale and failed with "whisperlargev3 언어를 지원하지 않습니다".
/// The locale is documented as optional, so following the usage text was enough to hit it.
let valueTakingFlags: Set<String> = [
    "--url", "--engine", "--cohere-mode", "--vocabulary", "--speakers", "--min-speakers",
    "--max-speakers", "--diar-threshold", "--min-seg", "--fa", "--fb",
]

let positional: [String] = {
    var result: [String] = []
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if valueTakingFlags.contains(argument) {
            index += 2
        } else if argument.hasPrefix("--") {
            index += 1
        } else {
            result.append(argument)
            index += 1
        }
    }
    return result
}()

/// A link to fetch with yt-dlp instead of an audio file already on disk.
///
/// The download path only existed behind the app's UI, so verifying it meant clicking. It is
/// the same `YouTubeImporter` call the app makes, so what this exercises is the real thing.
let link: String? = {
    guard let index = arguments.firstIndex(of: "--url"), index + 1 < arguments.count else {
        return nil
    }
    return arguments[index + 1]
}()

/// With `--url` there is no file argument, so the locale moves to the front.
let path: String?
let localeIdentifier: String
if link != nil {
    path = nil
    localeIdentifier = positional.first ?? "ko-KR"
} else {
    guard let first = positional.first else { usage() }
    path = first
    localeIdentifier = positional.count > 1 ? positional[1] : "ko-KR"
}
let skipsDiarization = arguments.contains("--no-diarization")
let inPersonMode = arguments.contains("--in-person")
/// Print the attribution report instead of the transcript.
///
/// The measurement it exists for: on a real 63.7-minute meeting the count of sentence-cutting
/// transitions sits near 30 and does not move for any setting tried. Re-run this after a
/// FluidAudio upgrade to find out whether that finally changed.
let reportsAttribution = arguments.contains("--attribution")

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

let cohereAutoLang = arguments.contains("--cohere-auto-lang")

let cohereStyle: CohereTranscriptStyle = {
    guard let index = arguments.firstIndex(of: "--cohere-mode") else { return .verbatim }
    guard index + 1 < arguments.count,
        let parsed = CohereTranscriptStyle(rawValue: arguments[index + 1].lowercased())
    else {
        print("✗ --cohere-mode 뒤에는 clean 또는 verbatim 이 와야 합니다.")
        exit(2)
    }
    return parsed
}()

enum EvalEngineSelection {
    case allMeetingEngines
    case meeting(TranscriptionEngine)
    case cohere([CohereModelVariant])
}

let engineSelection: EvalEngineSelection = {
    guard let index = arguments.firstIndex(of: "--engine") else { return .allMeetingEngines }
    guard index + 1 < arguments.count else {
        print("✗ --engine 값이 필요합니다.")
        exit(2)
    }
    let raw = arguments[index + 1]
    if let engine = TranscriptionEngine(rawValue: raw) {
        return .meeting(engine)
    }
    switch raw {
    case "cohere2Nano", "cohere-2-nano", "2.0-nano":
        return .cohere([.transcribe2Nano])
    case "cohere2", "cohere-2", "2.0":
        return .cohere([.transcribe2])
    case "cohere":
        return .cohere([.transcribe2Nano, .transcribe2])
    default:
        let names =
            (TranscriptionEngine.allCases.map(\.rawValue) + ["cohere2Nano", "cohere2", "cohere"])
            .joined(separator: ", ")
        print("✗ --engine 뒤에는 다음 중 하나가 와야 합니다: \(names)")
        exit(2)
    }
}()

let selectedEngine: TranscriptionEngine? = {
    if case .meeting(let engine) = engineSelection { return engine }
    return nil
}()

/// Last percentage printed, behind a lock.
///
/// The progress callback is `@Sendable` and arrives off the main actor, so it cannot touch a
/// top-level `var`. Printing only on change keeps a per-chunk stream down to a readable ladder.
final class ProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func shouldPrint(_ percent: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard percent != last else { return false }
        last = percent
        return true
    }
}

/// Fetches `link` with yt-dlp and returns what it wrote.
func downloadedTrack(from link: String) async -> URL {
    guard YouTubeImporter.isSupportedURL(link) else {
        print("✗ 가져올 수 없는 주소입니다: \(link)")
        exit(1)
    }
    guard let tool = YouTubeImporter.locateTool() else {
        print(
            """
            ✗ yt-dlp 를 찾지 못했습니다. 다음 위치를 봅니다:
              \(YouTubeImporter.searchPaths.joined(separator: "\n  "))
              설치: brew install yt-dlp
            """)
        exit(1)
    }

    print("\n▸ 링크에서 가져오기 (\(tool.path))")
    let gate = ProgressGate()
    let start = Date()
    do {
        let file = try await YouTubeImporter.download(link, tool: tool) { fraction in
            let percent = Int(fraction * 100)
            if gate.shouldPrint(percent) { print("  \(percent)%") }
        }
        print("  \(file.lastPathComponent) · \(elapsed(since: start))")
        return file
    } catch {
        print("  ✗ 실패: \(error.localizedDescription)")
        exit(1)
    }
}

let inputURL: URL
if let link {
    inputURL = await downloadedTrack(from: link)
} else {
    inputURL = URL(fileURLWithPath: path!)
    guard FileManager.default.fileExists(atPath: inputURL.path) else {
        print("✗ 파일을 찾을 수 없습니다: \(inputURL.path)")
        exit(1)
    }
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

// MARK: - Diarization, run once and shared by meeting engines

let runsCohereOnly: Bool = {
    if case .cohere = engineSelection { return true }
    return false
}()

var spans: [DiarizedSpan] = []
if !skipsDiarization && !runsCohereOnly {
    let start = Date()
    print("\n▸ 화자분리 (FluidAudio 0.18.6+ / pyannote community-1)")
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

// MARK: - Cohere Transcribe 2 evaluation path

if case .cohere(let variants) = engineSelection {
    for variant in variants {
        print("\n" + String(repeating: "-", count: 72))
        print(
            "▸ \(variant.displayName) (mode=\(cohereStyle.rawValue), lang=\(cohereAutoLang ? "auto" : localeIdentifier))"
        )
        let transcriber = CohereTranscriber(variant: variant)
        let prepStart = Date()
        do {
            try await transcriber.prepare()
            let prepared = elapsed(since: prepStart)

            let output = try await transcriber.transcribeText(
                fileURL: fileURL,
                locale: cohereAutoLang ? nil : locale,
                style: cohereStyle,
                autoDetectLanguage: cohereAutoLang)
            let finalText = VocabularyCorrection.apply(to: output.text, vocabulary: vocabulary)
            let wordCount = finalText.split(whereSeparator: { $0.isWhitespace }).count
            let rtf = String(format: "%.1fx", output.realTimeFactor)
            let enc = String(format: "%.2f", output.encoderSeconds)
            let dec = String(format: "%.2f", output.decoderSeconds)
            let tot = String(format: "%.2f", output.totalSeconds)
            print(
                "  모델 준비 \(prepared) · 전사 \(tot)초 (enc \(enc)s / dec \(dec)s · \(rtf) 실시간) · 단어 \(wordCount)개 · cappedWindows \(output.cappedWindows)"
            )
            print("")
            print("  \(finalText)")
        } catch {
            print("  ✗ 실패: \(error.localizedDescription)")
        }
    }
    print("\n" + String(repeating: "=", count: 72))
    exit(0)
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

        if reportsAttribution {
            // The transcript itself is suppressed here: an hour of meeting is hundreds of
            // lines, and the point of this mode is the handful of places worth reading.
            let report = TranscriptAttribution.report(segments: combined.segments, spans: spans)
            print("")
            print(
                "  턴 \(report.turns)개 · 전환 \(report.transitions)개 · 중앙 턴 길이 "
                    + "\(String(format: "%.0f", report.medianTurnDuration))초")
            print("  화자분리 구간 \(report.spans)개 (2초 이하 \(report.shortSpans)개)")
            print(
                "  문장을 자른 전환: \(report.suspects.count)개 "
                    + "(\(String(format: "%.0f", report.suspectRate * 100))%)")
            print("")
            for suspect in report.suspects {
                print("  [\(timecode(suspect.at))] \(suspect.from)→\(suspect.to)")
                print("      …\(suspect.before) ⟂ \(suspect.after)…")
            }
        } else {
            print("")
            for segment in combined.segments {
                let name =
                    combined.speakers.first { $0.id == segment.speakerID }?.displayName
                    ?? segment.speakerID
                print("  [\(timecode(segment.range.start))] \(name): \(segment.text)")
            }
        }
    } catch {
        print("  ✗ 실패: \(error.localizedDescription)")
    }
}

print("\n" + String(repeating: "=", count: 72))
