import AVFoundation
import CoreMedia
import Foundation
import OSLog
import Speech

/// Transcribes with Apple's on-device speech models (`SpeechAnalyzer`, macOS 26).
///
/// The fast option: the models ship with the OS, need almost no download, and transcribe far
/// quicker than real time. ``WhisperTranscriber`` is the default because it is markedly more
/// accurate on Korean — on a 33 s synthetic meeting this engine dropped one utterance entirely
/// and reduced another to two syllables — but this is the right choice when turnaround matters
/// more than transcript quality, or when the ~630 MB Whisper download is unwelcome.
///
/// `.audioTimeRange` is requested so every run of the result carries the span it was spoken
/// in. Those spans are what ``TranscriptMerger`` matches against diarizer output; without
/// them, speaker attribution could only work at whole-utterance granularity.
public actor AppleTranscriber: Transcribing {

    public enum TranscriptionError: Error, LocalizedError {
        case localeNotSupported(Locale)
        case transcriberUnavailable

        public var errorDescription: String? {
            switch self {
            case .localeNotSupported(let locale):
                let name = Locale.current.localizedString(forIdentifier: locale.identifier)
                return "On-device transcription is not available for \(name ?? locale.identifier)."
            case .transcriberUnavailable:
                return "The on-device speech recognizer is unavailable on this Mac."
            }
        }
    }

    private let log = Logger(subsystem: "app.voicelog", category: "AppleTranscriber")

    public init() {}

    /// Locales Apple can transcribe on this Mac, whether or not the assets are downloaded.
    public static func supportedLocales() async -> [Locale] {
        await SpeechTranscriber.supportedLocales
    }

    /// Locales whose models are already on disk, so transcription starts instantly.
    public static func installedLocales() async -> [Locale] {
        await SpeechTranscriber.installedLocales
    }

    /// Downloads the model assets for `locale` if needed.
    ///
    /// Separated from ``transcribe(fileURL:locale:)`` so the UI can pay this cost up front
    /// with a progress bar instead of stalling when the user stops a recording.
    public func prepare(for locale: Locale) async throws {
        let transcriber = Self.makeTranscriber(locale: locale)
        try await Self.installAssetsIfNeeded(for: transcriber, locale: locale)
    }

    /// Transcribes one track.
    ///
    /// - Returns: Words in chronological order. Runs the recognizer emits without a time
    ///   range are skipped, since an untimed word cannot be attributed to a speaker.
    public func transcribe(fileURL: URL, locale: Locale) async throws -> [TimedWord] {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.transcriberUnavailable }

        let transcriber = Self.makeTranscriber(locale: locale)
        try await Self.installAssetsIfNeeded(for: transcriber, locale: locale)

        let audioFile = try AVAudioFile(forReading: fileURL)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        // No `AnalysisContext.contextualStrings` here, though the API takes one. Measured on a
        // Korean clip containing a coined project name and an uncommon surname, supplying both
        // as contextual strings changed the transcript by not one character. The vocabulary is
        // applied to the finished transcript instead; see `VocabularyCorrection`.

        // Results arrive on their own stream, so collection has to be in flight before the
        // analyzer is told to consume the file.
        let collector = Task {
            var words: [TimedWord] = []
            for try await result in transcriber.results {
                words.append(contentsOf: Self.timedWords(in: result.text))
            }
            return words
        }

        do {
            _ = try await analyzer.analyzeSequence(from: audioFile)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            collector.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }

        let words = try await collector.value
        log.info("Transcribed \(fileURL.lastPathComponent): \(words.count) timed word(s).")
        return words
    }

    // MARK: - Helpers

    private static func makeTranscriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange])
    }

    private static func installAssetsIfNeeded(
        for transcriber: SpeechTranscriber, locale: Locale
    ) async throws {
        let supported = await SpeechTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) })
        else {
            throw TranscriptionError.localeNotSupported(locale)
        }

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
        {
            try await request.downloadAndInstall()
        }
        // Reserving keeps the assets from being evicted between recordings. Hitting the
        // reservation limit is not fatal — the model still works, it may just be re-fetched.
        _ = try? await AssetInventory.reserve(locale: locale)
    }

    /// Extracts one ``TimedWord`` per attributed run that carries an audio time range.
    private static func timedWords(in text: AttributedString) -> [TimedWord] {
        var words: [TimedWord] = []
        for run in text.runs {
            guard let span = run.audioTimeRange else { continue }
            let fragment = String(text[run.range].characters)
            guard !fragment.isEmpty else { continue }
            words.append(
                TimedWord(
                    text: fragment,
                    range: TimeRange(
                        start: span.start.seconds,
                        end: span.end.seconds)))
        }
        return words
    }
}
