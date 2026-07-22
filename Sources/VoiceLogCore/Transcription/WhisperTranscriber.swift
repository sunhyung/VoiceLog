import Foundation
import OSLog
import WhisperKit

/// Transcribes with OpenAI Whisper large-v3, running on Core ML via WhisperKit.
///
/// This is the native equivalent of the common `mlx-whisper` Python setup — same model
/// family, no Python runtime, no `ffmpeg`, and no Hugging Face token, so it can ship inside
/// a signed `.app`.
///
/// Whisper is offered because it generally handles Korean/English code-switching better than
/// Apple's recognizer, which is exactly the shape of a lot of real meetings. The cost is a
/// ~630 MB first-run download and slower processing.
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

    public init() {}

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
            // Whisper hallucinates text over long silences, and a meeting track is mostly
            // silence for whichever side is listening. VAD chunking skips those stretches.
            chunkingStrategy: .vad)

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
