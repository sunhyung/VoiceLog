import AVFoundation
import FluidAudio
import Foundation
import OSLog

/// NVIDIA Nemotron 3.5 ASR Streaming Multilingual 0.6B, run on the Neural Engine through FluidAudio.
///
/// Uses `FluidInference/Nemotron-3.5-ASR-Streaming-Multilingual-0.6b-CoreML`
/// (`StreamingNemotronMultilingualAsrManager`), which extends NVIDIA's FastConformer-RNNT
/// architecture to 32 out-of-the-box locales — including Korean (`ko-KR`), Japanese (`ja-JP`),
/// Mandarin (`zh-CN`), Turkish (`tr-TR`) and Norwegian (`nb-NO`) — via language-ID prompt
/// conditioning.
///
/// Measured on the same five 60 s excerpts of the 63.7-minute seven-speaker Korean sprint
/// meeting used to evaluate ``WhisperTranscriber`` and ``AppleTranscriber``:
///
/// - **Speed**: 3.4 s across 300 s of audio (**88x real time**), after a ~634 MB first-run
///   model download (`multilingual/2240ms`).
/// - **Domain terms**: **12 of 29 (41%)**, against Apple's 14 of 29 (48%, 143x real time,
///   no download) and Whisper large-v3's 23 of 29 (79%, 9x real time, ~626 MB download).
/// - **Why it trails on Korean sprint meetings**: Under the `ko-KR` prompt (`prompt_id = 14`),
///   the 0.6B RNN-T decoder writes English acronyms and code-switched phrases phonetically in
///   Hangul (`AI` → `에이 아이`, `API` → `에이 피 아이`, `FSE` → `에프 에스 이`, `GitHub` → `기톱`,
///   `PR` → `피할`/`피아를`, `What can be improved` → `와켄비 인프루부도`), and makes more
///   phonetic substitutions on technical terms (`DB 스키마` → `티비 스키마`, `커먼 모듈` → `터먼모들`,
///   `인셉션 스테이지` → `인세전 스테이즈`, `한 팀장님` → `항측장님`). Switching the prompt to
///   `"auto"` (`prompt_id = 101`) worsened Korean recognition (`인셉션 스테이지` → `Rince`).
public struct NemotronTranscriber: Transcribing {

    private static let log = Logger(subsystem: "app.voicelog", category: "NemotronTranscriber")

    /// Recommended chunk tier (2240 ms) from FluidAudio's benchmark matrix:
    /// the 13,087-token multilingual joint fits the ANE working set efficiently at 2.24 s,
    /// whereas 560 ms / 1120 ms suffer 3–4x lower throughput on CJK/multilingual tokens.
    public static let chunkMilliseconds: Int = 2240

    /// Shortest clip accepted (aligned with `ParakeetTranscriber.minimumAudioDuration`).
    public static let minimumAudioDuration: TimeInterval = 0.3

    public init() {}

    // MARK: - Languages

    /// Canonical BCP-47 language codes for the 32 out-of-the-box locales (19 transcription-ready
    /// + 13 broad-coverage) documented by `nvidia/nemotron-3.5-asr-streaming-0.6b`, keyed by
    /// lowercased ISO 639-1 language code.
    ///
    /// Adaptation-only locales (`el`, `he`, `lt`, `lv`, `mt`, `nn`, `sl`, `th`) are excluded
    /// because NVIDIA documents them as requiring fine-tuning before they can transcribe.
    private static let canonicalPromptCodeByLanguage: [String: String] = [
        "ar": "ar-AR",
        "bg": "bg-BG",
        "cs": "cs-CZ",
        "da": "da-DK",
        "de": "de-DE",
        "en": "en-US",
        "es": "es-US",
        "et": "et-EE",
        "fi": "fi-FI",
        "fr": "fr-FR",
        "hi": "hi-IN",
        "hr": "hr-HR",
        "hu": "hu-HU",
        "it": "it-IT",
        "ja": "ja-JP",
        "ko": "ko-KR",
        "nb": "nb-NO",
        "nl": "nl-NL",
        "no": "nb-NO",
        "pl": "pl-PL",
        "pt": "pt-BR",
        "ro": "ro-RO",
        "ru": "ru-RU",
        "sk": "sk-SK",
        "sv": "sv-SE",
        "tr": "tr-TR",
        "uk": "uk-UA",
        "vi": "vi-VN",
        "zh": "zh-CN",
    ]

    /// Regional overrides supported directly by the model's `prompt_dictionary`.
    private static let regionalPromptOverrides: Set<String> = [
        "en-US", "en-GB",
        "es-US", "es-ES",
        "fr-FR", "fr-CA",
        "pt-BR", "pt-PT",
        "zh-CN", "zh-TW",
    ]

    /// Languages this engine can transcribe out of the box.
    public static let supportedLocales: [Locale] = canonicalPromptCodeByLanguage.keys
        .filter { $0 != "no" }  // "nb" is the canonical BCP-47 code for Norwegian Bokmål
        .sorted()
        .map { Locale(identifier: $0) }

    /// Maps a `Locale` to the prompt-dictionary key expected by
    /// `StreamingNemotronMultilingualAsrManager.setLanguage(_:)`, or `nil` if unsupported.
    static func languageCode(for locale: Locale) -> String? {
        guard let lang = locale.language.languageCode?.identifier.lowercased() else {
            return nil
        }
        if let region = locale.region?.identifier.uppercased() {
            let combined = "\(lang)-\(region)"
            if regionalPromptOverrides.contains(combined) {
                return combined
            }
        }
        return canonicalPromptCodeByLanguage[lang]
    }

    // MARK: - Transcribing

    public func prepare(for locale: Locale) async throws {
        let code = Self.languageCode(for: locale) ?? "auto"
        _ = try await Self.sharedModels(forLanguageCode: code)
    }

    public func transcribe(fileURL: URL, locale: Locale) async throws -> [TimedWord] {
        if let duration = AudioProbe.duration(of: fileURL), duration < Self.minimumAudioDuration {
            Self.log.info(
                "Skipping \(fileURL.lastPathComponent, privacy: .public): shorter than Nemotron's floor"
            )
            return []
        }

        let promptLang = Self.languageCode(for: locale) ?? "auto"
        let shared = try await Self.sharedModels(forLanguageCode: promptLang)

        let manager = StreamingNemotronMultilingualAsrManager()
        try await manager.loadFromShared(shared)
        await manager.setLanguage(promptLang)
        defer { Task { await manager.cleanup() } }

        let audioFile = try AVAudioFile(forReading: fileURL)
        let blockSeconds: Double = 60
        let blockFrames = AVAudioFrameCount(audioFile.processingFormat.sampleRate * blockSeconds)
        let converter = AudioConverter()

        while audioFile.framePosition < audioFile.length {
            let remaining = AVAudioFrameCount(audioFile.length - audioFile.framePosition)
            let thisFrames = min(blockFrames, remaining)
            guard
                let block = AVAudioPCMBuffer(
                    pcmFormat: audioFile.processingFormat,
                    frameCapacity: thisFrames
                )
            else {
                break
            }
            try audioFile.read(into: block, frameCount: thisFrames)
            let blockSamples = try converter.resampleBuffer(block)
            _ = try await manager.process(samples: blockSamples)
        }

        let (_, tokenTimings) = try await manager.finishWithTokenTimings()
        guard !tokenTimings.isEmpty else {
            Self.log.error("Nemotron returned no token timings; dropping transcript")
            return []
        }

        return ParakeetTranscriber.timedWords(from: buildWordTimings(from: tokenTimings))
    }

    // MARK: - Models

    private static let modelStore = ModelStore()

    private static func sharedModels(
        forLanguageCode languageCode: String
    ) async throws -> SharedNemotronMultilingualModels {
        try await modelStore.models(forLanguageCode: languageCode)
    }

    private actor ModelStore {
        private var loadedByDirectory: [String: SharedNemotronMultilingualModels] = [:]

        func models(
            forLanguageCode languageCode: String
        ) async throws -> SharedNemotronMultilingualModels {
            let folder = StreamingNemotronMultilingualAsrManager.languageDirectory(
                for: languageCode)
            if let existing = loadedByDirectory[folder] {
                return existing
            }
            let models = try await StreamingNemotronMultilingualAsrManager.downloadAndPreloadShared(
                languageCode: languageCode,
                chunkMs: NemotronTranscriber.chunkMilliseconds
            )
            loadedByDirectory[folder] = models
            return models
        }
    }
}
