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
    /// NVIDIA Nemotron 3.5 ASR Streaming Multilingual 0.6B on the Neural Engine, via FluidAudio.
    case nemotron35Asr

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .apple: return "Apple 음성 인식"
        case .whisperLargeV3: return "Whisper large-v3"
        case .parakeetV3: return "Parakeet v3 (빠름)"
        case .nemotron35Asr: return "Nemotron 3.5 ASR"
        }
    }

    public var summary: String {
        switch self {
        case .apple:
            return "빠르고 가볍습니다. 모델이 시스템에 포함되어 있어 추가 다운로드가 적습니다."
        case .whisperLargeV3:
            return "한국어·영어 혼용에 더 강합니다. 첫 실행 시 약 630MB를 내려받고, 처리 시간도 더 깁니다."
        case .parakeetV3:
            return "Neural Engine에서 훨씬 빠르게 처리합니다. 긴 회의에 유리하지만 유럽 언어 전용이라 한국어·일본어·중국어는 지원하지 않습니다."
        case .nemotron35Asr:
            return "NVIDIA Nemotron 3.5 다국어 스트리밍 모델(0.6B)을 Neural Engine에서 실행합니다. 한국어를 포함한 다국어를 빠르게 처리합니다."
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
        case .nemotron35Asr: return NemotronTranscriber()
        }
    }

    /// Languages this engine can transcribe.
    public func supportedLocales() async -> [Locale] {
        switch self {
        case .apple: return await AppleTranscriber.supportedLocales()
        case .whisperLargeV3: return WhisperTranscriber.supportedLocales
        case .parakeetV3: return ParakeetTranscriber.supportedLocales
        case .nemotron35Asr: return NemotronTranscriber.supportedLocales
        }
    }
}
