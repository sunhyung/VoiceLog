import Foundation
import OSLog
import WhisperKit

/// Transcribes with OpenAI Whisper large-v3, running on Core ML via WhisperKit.
///
/// This is the native equivalent of the common `mlx-whisper` Python setup — same model
/// family, no Python runtime, no `ffmpeg`, and no Hugging Face token, so it can ship inside
/// a signed `.app`.
///
/// The default engine, chosen on measured Korean accuracy. First on a 33 s synthetic
/// three-speaker meeting — 5 of 7 utterances exact against 2 of 7 for ``AppleTranscriber`` —
/// and since confirmed on a real 63.7-minute seven-speaker Korean sprint meeting, sampled as
/// five 60 s excerpts: of 29 domain terms whose correct spelling is not in doubt, Whisper got
/// 23 (79%) against Apple's 14 (48%). Apple returned 기톱 for GitHub, 클론 for 클로드, 개선상
/// for 개선사항, TV 스키마 for DB 스키마, and 백앤드 for 백엔드 at every occurrence.
///
/// The cost is a ~630 MB first-run download and, over those same excerpts, 9x real time against
/// Apple's 143x — an hour of meeting in about seven minutes rather than about half a minute.
///
/// Korean/English code-switching is the widest margin, and it is no longer a reputation. An
/// earlier note here recorded it as explicitly unverified, because synthesised Korean speech
/// spells Latin words out letter by letter and so could not contain any; human audio settles
/// it. Where a speaker said "What can be improved" and "PR", Whisper wrote both. Apple wrote
/// 왓캔비 인프로브도 and 피아을.
///
/// Apple is not uniformly behind, and the exception is worth keeping in view: on the one
/// excerpt that was a single speaker talking uninterrupted, Apple won, and Whisper made the
/// only meaning-inverting error in the comparison — "부스트업 하는 걸로 했거든요" came back as
/// "부스팅업 하는 것도 모르거든요". This is the better default, not a strictly better engine.
///
/// - Important: This engine is **not deterministic on every recording.** One 60 s excerpt was
///   transcribed three times, unchanged, and came back three different ways — "굉장한 바틀릭이
///   됐어요" once and "바틀를 얘기했어요" another, with the filler words counted differently each
///   run. Two other excerpts from the same meeting were identical when repeated, so this is not
///   general randomness.
///
///   The mechanism is `DecodingOptions`, whose defaults this uses. Decoding starts at
///   `temperature` 0, which is greedy and repeatable, but a result tripping
///   `compressionRatioThreshold` (2.4) or `logProbThreshold` (-1.0) is retried up to
///   `temperatureFallbackCount` (5) times, each at a temperature 0.2 higher. Sampling above 0
///   is stochastic, so any recording that falls back stops being reproducible. The excerpt that
///   varied is the one full of "아 아 아 아 앗 뜨거 뜨거" — genuinely repetitive speech, which
///   scores as repetitive exactly like the hallucinated loops that threshold exists to catch —
///   and it took 11.7 s against roughly 5 s for the others, which is the extra decode passes.
///
///   Left alone deliberately. `temperatureFallbackCount: 0` would make every run repeatable and
///   would also hand back the failed greedy decode on precisely the audio that needed another
///   attempt. The consequence worth remembering is that re-processing a recording can produce a
///   slightly different transcript from the same audio and the same settings.
///
/// - Important: Like ``DiarizationEngine``, this is a class rather than an actor because
///   `WhisperKit` is a non-`Sendable` class with nonisolated async methods. It must not be
///   driven from two tasks at once; ``MeetingProcessor`` is an actor and calls it serially.
public final class WhisperTranscriber: Transcribing, @unchecked Sendable {

    public enum WhisperError: Error, LocalizedError {
        case languageNotSupported(Locale)

        public var errorDescription: String? {
            switch self {
            case .languageNotSupported(let locale):
                let name = L10n.activeLocale.localizedString(forIdentifier: locale.identifier)
                return L10n.tr("Whisper는 %@ 언어를 지원하지 않습니다.", name ?? locale.identifier)
            }
        }
    }

    /// Argmax's recommended variant for maximum multilingual accuracy.
    public static let modelVariant = "large-v3-v20240930_626MB"

    /// Whisper's languages, as locales.
    public static var supportedLocales: [Locale] {
        Set(Constants.languages.values).sorted().map { Locale(identifier: $0) }
    }

    private let log = Logger(subsystem: "app.voicelog", category: "WhisperTranscriber")
    private var pipeline: WhisperKit?
    private let chunkingStrategy: ChunkingStrategy

    /// - Parameter chunkingStrategy: `.none` by default, and deliberately so. WhisperKit's
    ///   `.vad` strategy splits audio longer than 30 s into chunks it transcribes separately —
    ///   and `VADAudioChunker.updateSeekOffsetsForResults` *silently discards* any chunk that
    ///   fails, logging at debug level. On a 38 s test file that lost the first 19 seconds with
    ///   no error surfaced. `.none` uses Whisper's own sequential 30 s window loop instead,
    ///   which cannot drop audio. Hallucination over silence is already handled by
    ///   `noSpeechThreshold` and `compressionRatioThreshold`, not by chunking.
    public init(chunkingStrategy: ChunkingStrategy = .none) {
        self.chunkingStrategy = chunkingStrategy
    }

    public func prepare(for locale: Locale) async throws {
        guard Self.whisperLanguageCode(for: locale) != nil else {
            throw WhisperError.languageNotSupported(locale)
        }
        _ = try await loadPipeline()
    }

    public func transcribe(fileURL: URL, locale: Locale) async throws -> [TimedWord] {
        try await transcribe(fileURL: fileURL, locale: locale, prompt: nil)
    }

    public func transcribe(fileURL: URL, locale: Locale, prompt: String?) async throws -> [TimedWord] {
        guard let languageCode = Self.whisperLanguageCode(for: locale) else {
            throw WhisperError.languageNotSupported(locale)
        }
        let pipeline = try await loadPipeline()

        var promptTokens: [Int]?
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let tokenizer = pipeline.tokenizer {
            let encoded = tokenizer.encode(text: " " + prompt.trimmingCharacters(in: .whitespacesAndNewlines))
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            if !encoded.isEmpty {
                promptTokens = encoded
            }
        }

        func makeOptions(withPromptTokens tokens: [Int]?) -> DecodingOptions {
            DecodingOptions(
                task: .transcribe,
                language: languageCode,
                // Strip `<|ko|>`-style markers so they cannot leak into the transcript.
                skipSpecialTokens: true,
                // Word-level timings are what keep speaker attribution precise. Without them a
                // whole Whisper segment would go to one speaker, and a segment often spans a
                // speaker change.
                wordTimestamps: true,
                promptTokens: tokens,
                // Disable WhisperKit's `firstTokenLogProbThreshold` (default -1.5). In WhisperKit's
                // TextDecoder, `isFirstToken` fires at `tokenIndex == 0` — which is STILL inside
                // the prefill sequence (`<|startofprev|>` when `promptTokens` is non-empty). The
                // predicted log-prob right after `<|startofprev|>` is routinely below -1.5, which
                // aborts the entire 30 s window with zero words and silently drops most of a long
                // meeting when a custom vocabulary is configured.
                firstTokenLogProbThreshold: nil,
                chunkingStrategy: chunkingStrategy)
        }

        var promptedWords: [TimedWord] = []
        if let promptTokens {
            let optionsWithPrompt = makeOptions(withPromptTokens: promptTokens)
            do {
                let results = try await pipeline.transcribe(
                    audioPath: fileURL.path, decodeOptions: optionsWithPrompt)
                promptedWords = Self.timedWords(in: results)
                let coverage = Self.windowCoverage(
                    of: promptedWords, duration: AudioProbe.duration(of: fileURL))
                if !promptedWords.isEmpty, coverage >= Self.minPromptedCoverage {
                    log.info("Transcribed with prompt \(fileURL.lastPathComponent): \(promptedWords.count) timed word(s).")
                    return promptedWords
                }
                // A vocabulary prompt can make Whisper emit end-of-text on most 30 s windows of a
                // long recording. That is not zero words — a handful of paragraphs survive — so an
                // all-or-nothing check let a 90-minute meeting through as nine paragraphs.
                log.notice(
                    "Prompt decode covered \(Int(coverage * 100))% of windows (\(promptedWords.count) words); retrying unprompted.")
            } catch {
                log.warning("Prompt decode failed (\(error.localizedDescription)); falling back to unprompted decode.")
            }
        }

        let defaultOptions = makeOptions(withPromptTokens: nil)
        let results = try await pipeline.transcribe(
            audioPath: fileURL.path, decodeOptions: defaultOptions)
        let words = Self.timedWords(in: results)
        log.info("Transcribed \(fileURL.lastPathComponent): \(words.count) timed word(s).")
        // Keep whichever run recovered more speech; the prompted one still wins on genuinely
        // sparse audio where both are short.
        return promptedWords.count > words.count ? promptedWords : words
    }

    /// Below this share of 30 s windows containing words, a prompted decode is retried unprompted.
    static let minPromptedCoverage: Double = 0.5

    /// Share of Whisper's 30 s windows that contain at least one word start, 0…1.
    ///
    /// Returns 1 for recordings of two minutes or less (or unknown length): there are too few
    /// windows for the ratio to mean anything, and a short clip with pauses is normal.
    static func windowCoverage(of words: [TimedWord], duration: TimeInterval?) -> Double {
        guard let duration, duration > 120 else { return 1 }
        let windowLength: TimeInterval = 30
        let total = Int((duration / windowLength).rounded(.up))
        guard total > 0 else { return 1 }
        let covered = Set(words.map { Int($0.range.start / windowLength) }).count
        return min(1, Double(covered) / Double(total))
    }

    // MARK: - Helpers

    /// Shared across transcriber instances so `prepareModels()` at launch and subsequent
    /// recordings or dictation runs reuse the same compiled Core ML pipeline instead of
    /// reloading a 626 MB model from disk on every invocation.
    private static let pipelineStore = PipelineStore()

    private func loadPipeline() async throws -> WhisperKit {
        if let pipeline { return pipeline }
        let loaded = try await Self.pipelineStore.pipeline(log: log).kit
        self.pipeline = loaded
        return loaded
    }

    private struct UncheckedPipeline: @unchecked Sendable {
        let kit: WhisperKit
    }

    private actor PipelineStore {
        private var cached: UncheckedPipeline?

        func pipeline(log: Logger) async throws -> UncheckedPipeline {
            if let cached { return cached }
            log.info("Loading Whisper model \(WhisperTranscriber.modelVariant)…")
            let kit = try await WhisperKit(
                WhisperKitConfig(
                    model: WhisperTranscriber.modelVariant, verbose: false, logLevel: .error))
            // Constructing WhisperKit does not load the models; the first `transcribe` call does.
            // That defeats `prepare(for:)`, which exists so the wait happens while the user is
            // still setting up rather than at the moment they stop a meeting — and it leaves
            // everything WhisperKit populates during loading, `tokenizer` included, missing until
            // the first transcription is already under way.
            try await kit.loadModels()
            let wrapped = UncheckedPipeline(kit: kit)
            cached = wrapped
            return wrapped
        }
    }

    /// Maps a locale such as `ko-KR` to Whisper's two-letter code (`ko`).
    static func whisperLanguageCode(for locale: Locale) -> String? {
        guard let code = locale.language.languageCode?.identifier.lowercased() else { return nil }
        return Constants.languages.values.contains(code) ? code : nil
    }

    /// Flattens Whisper's segments into words, preserving the exact substrings so that
    /// concatenating them reproduces the original spacing.
    static func timedWords(in results: [TranscriptionResult]) -> [TimedWord] {
        var words: [TimedWord] = []
        for result in results {
            for segment in result.segments {
                if let timings = segment.words, !timings.isEmpty {
                    for timing in timings where !timing.word.isEmpty {
                        words.append(
                            TimedWord(
                                text: timing.word,
                                range: TimeRange(
                                    start: TimeInterval(timing.start),
                                    end: TimeInterval(timing.end))))
                    }
                } else {
                    // Word timings can be missing when the decoder falls back. Segment
                    // granularity is coarser but far better than dropping the speech.
                    let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    words.append(
                        TimedWord(
                            text: text,
                            range: TimeRange(
                                start: TimeInterval(segment.start),
                                end: TimeInterval(segment.end))))
                }
            }
        }
        return words.sorted { $0.range < $1.range }
    }
}
