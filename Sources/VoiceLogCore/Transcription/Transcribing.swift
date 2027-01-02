import Foundation

/// Turns one audio track into timed words.
///
/// The abstraction exists because the two engines have genuinely different strengths rather
/// than one superseding the other: Apple's recognizer is instant and built into the OS, while
/// Whisper large-v3 is markedly better at Korean/English code-switching but costs a ~630 MB
/// download and noticeably longer processing. Which one wins depends on the meeting, so the
/// choice belongs to the user.
public protocol Transcribing: Sendable {
    /// Loads or downloads whatever the engine needs before ``transcribe(fileURL:locale:)``.
    ///
    /// Kept separate so the UI can pay a first-run download up front, with a progress
    /// indicator, instead of appearing to hang when the user stops a recording.
    func prepare(for locale: Locale) async throws

    /// - Returns: Words in chronological order. Anything the engine cannot time is dropped,
    ///   since an untimed word cannot be attributed to a speaker.
    func transcribe(fileURL: URL, locale: Locale) async throws -> [TimedWord]

    /// Transcribes with an optional context prompt biasing the recognition toward specific terms.
    func transcribe(fileURL: URL, locale: Locale, prompt: String?) async throws -> [TimedWord]
}

public extension Transcribing {
    func transcribe(fileURL: URL, locale: Locale, prompt: String?) async throws -> [TimedWord] {
        try await transcribe(fileURL: fileURL, locale: locale)
    }
}

/// The speech-recognition backends VoiceLog can use.
public enum TranscriptionEngine: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Apple's on-device `SpeechAnalyzer` (macOS 26).
    case apple
    /// OpenAI Whisper large-v3 via WhisperKit's Core ML conversion.
    case whisperLargeV3
    /// NVIDIA Parakeet TDT v3 on the Neural Engine, via FluidAudio.
    case parakeetV3
    /// TinyASR: small INT4 models (~30–37 MiB per language pack) through a helper process.
    case tinyasr

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .apple: return L10n.tr("Apple 음성 인식")
        case .whisperLargeV3: return "Whisper large-v3"
        case .parakeetV3: return L10n.tr("Parakeet v3 (빠름)")
        case .tinyasr: return L10n.tr("engine.tinyasr.displayName")
        }
    }

    public var summary: String {
        switch self {
        case .apple:
            return L10n.tr("engine.apple.summary")
        case .whisperLargeV3:
            return L10n.tr("engine.whisper.summary")
        case .parakeetV3:
            return L10n.tr("engine.parakeet.summary")
        case .tinyasr:
            return L10n.tr("engine.tinyasr.summary")
        }
    }

    /// Deliberately takes no vocabulary. Each engine offers some way to be told about terms in
    /// advance and none of them worked — `VocabularyCorrection` records what was measured. The
    /// glossary is applied to the transcript these produce instead, which has the side benefit
    /// of behaving identically on all three.
    public func makeTranscriber() -> any Transcribing {
        switch self {
        case .apple: return AppleTranscriber()
        case .whisperLargeV3: return WhisperTranscriber()
        case .parakeetV3: return ParakeetTranscriber()
        case .tinyasr: return TinyASRTranscriber()
        }
    }

    /// Languages this engine can transcribe.
    public func supportedLocales() async -> [Locale] {
        switch self {
        case .apple: return await AppleTranscriber.supportedLocales()
        case .whisperLargeV3: return WhisperTranscriber.supportedLocales
        case .parakeetV3: return ParakeetTranscriber.supportedLocales
        case .tinyasr: return TinyASRTranscriber.supportedLocales
        }
    }
}
