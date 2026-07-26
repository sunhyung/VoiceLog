import Foundation
import OSLog
import WhisperKit

/// Transcribes with OpenAI Whisper large-v3, running on Core ML via WhisperKit.
///
/// This is the native equivalent of the common `mlx-whisper` Python setup — same model
/// family, no Python runtime, no `ffmpeg`, and no Hugging Face token, so it can ship inside
/// a signed `.app`.
///
/// The default engine, chosen on measured Korean accuracy: over a 33 s synthetic three-speaker
/// meeting it transcribed 5 of 7 utterances exactly, against 2 of 7 for ``AppleTranscriber``,
/// which additionally dropped one utterance entirely. The cost is a ~630 MB first-run download
/// and roughly 8x-real-time processing instead of Apple's ~100x.
///
/// Whisper is also reputed to handle Korean/English code-switching better, but that is *not*
/// verified here: synthesised Korean speech spells Latin words out letter by letter, so the
/// test audio could not contain real code-switching. Only human recordings can settle it.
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
                let name = Locale.current.localizedString(forIdentifier: locale.identifier)
                return "Whisper는 \(name ?? locale.identifier) 언어를 지원하지 않습니다."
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
        guard let languageCode = Self.whisperLanguageCode(for: locale) else {
            throw WhisperError.languageNotSupported(locale)
        }
        let pipeline = try await loadPipeline()

        let options = DecodingOptions(
            task: .transcribe,
            language: languageCode,
            // Strip `<|ko|>`-style markers so they cannot leak into the transcript.
            skipSpecialTokens: true,
            // Word-level timings are what keep speaker attribution precise. Without them a
            // whole Whisper segment would go to one speaker, and a segment often spans a
            // speaker change.
            wordTimestamps: true,
            // No `promptTokens` here, though WhisperKit accepts them and Whisper is documented
            // to bias toward a prompt. Measured on a 3.7 s Korean clip, a two-term prompt took
            // the transcript from 8 timed words to 0 — the words this app attributes speakers
            // with, gone. The vocabulary is applied to the finished transcript instead; see
            // `VocabularyCorrection`.
            chunkingStrategy: chunkingStrategy)

        let results = try await pipeline.transcribe(
            audioPath: fileURL.path, decodeOptions: options)

        let words = Self.timedWords(in: results)
        log.info("Transcribed \(fileURL.lastPathComponent): \(words.count) timed word(s).")
        return words
    }

    // MARK: - Helpers

    private func loadPipeline() async throws -> WhisperKit {
        if let pipeline { return pipeline }
        log.info("Loading Whisper model \(Self.modelVariant)…")
        let pipeline = try await WhisperKit(
            WhisperKitConfig(model: Self.modelVariant, verbose: false, logLevel: .error))
        // Constructing WhisperKit does not load the models; the first `transcribe` call does.
        // That defeats `prepare(for:)`, which exists so the wait happens while the user is
        // still setting up rather than at the moment they stop a meeting — and it leaves
        // everything WhisperKit populates during loading, `tokenizer` included, missing until
        // the first transcription is already under way.
        try await pipeline.loadModels()
        self.pipeline = pipeline
        return pipeline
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
