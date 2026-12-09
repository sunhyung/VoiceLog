import FluidAudio
import Foundation
import OSLog

/// Model checkpoints supported by ``CohereTranscriber`` via FluidAudio's Core ML / ANE pipeline.
public enum CohereModelVariant: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Cohere Transcribe 2.0 Nano (450M): INT8 encoder (~345 MB) + FP16 decoder (~160 MB).
    /// ~70 ms per 35 s window on the Neural Engine with ~45 MB steady-state RAM.
    case transcribe2Nano = "2.0-nano"
    /// Cohere Transcribe 2.0 (2B): FP16-only (~3.7 GB encoder + ~289 MB decoder).
    /// Top multilingual & code-switching accuracy (~1.3 s per 35 s window on ANE).
    case transcribe2 = "2.0"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .transcribe2Nano: return "Cohere Transcribe 2 Nano"
        case .transcribe2: return "Cohere Transcribe 2 (2B)"
        }
    }

    public var estimatedDownloadMB: Int {
        switch self {
        case .transcribe2Nano: return 505
        case .transcribe2: return 4000
        }
    }

    public var fluidModel: CohereAsrConfig.Model {
        switch self {
        case .transcribe2Nano: return .transcribe2Nano
        case .transcribe2: return .transcribe2
        }
    }
}

/// Output formatting style supported natively by Cohere Transcribe 2.0 prompt tokens.
public enum CohereTranscriptStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Drops fillers, false starts, and repetitions — ideal for dictation.
    case clean
    /// Preserves speech as spoken including fillers — ideal for verbatim review/evaluation.
    case verbatim

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clean: return L10n.tr("cohere.style.clean")
        case .verbatim: return L10n.tr("cohere.style.verbatim")
        }
    }

    public var fluidMode: CohereAsrConfig.TranscriptMode {
        switch self {
        case .clean: return .clean
        case .verbatim: return .verbatim
        }
    }
}

/// Result returned by ``CohereTranscriber`` including timing diagnostics for benchmarking.
public struct CohereTranscriptionOutput: Sendable, Equatable {
    public let text: String
    public let audioDurationSeconds: Double
    public let encoderSeconds: Double
    public let decoderSeconds: Double
    public let totalSeconds: Double
    public let cappedWindows: Int

    public init(
        text: String,
        audioDurationSeconds: Double,
        encoderSeconds: Double,
        decoderSeconds: Double,
        totalSeconds: Double,
        cappedWindows: Int
    ) {
        self.text = text
        self.audioDurationSeconds = audioDurationSeconds
        self.encoderSeconds = encoderSeconds
        self.decoderSeconds = decoderSeconds
        self.totalSeconds = totalSeconds
        self.cappedWindows = cappedWindows
    }

    /// Real-time factor multiplier (higher is faster, e.g. 50.0 means 50× real time).
    public var realTimeFactor: Double {
        guard totalSeconds > 0 else { return 0 }
        return audioDurationSeconds / totalSeconds
    }
}

/// Local Apple Silicon wrapper around FluidAudio's `CoherePipeline` for Cohere Transcribe 2.0
/// and 2.0 Nano.
///
/// FluidAudio 0.18.6 exposes text + token IDs (not yet the upstream encoder word-timestamp heads),
/// so this transcriber powers **system-wide dictation (F5)** — where word timestamps are unnecessary
/// and Nano's ~70 ms latency + `clean` mode shine — and **`voicelog-eval`** benchmarking against
/// Whisper large-v3 and Apple SpeechAnalyzer on real Korean/English meetings.
public struct CohereTranscriber: Sendable {

    private static let log = Logger(subsystem: "app.voicelog", category: "CohereTranscriber")

    /// Shortest clip worth passing to the model; shorter clips return empty text rather than noise.
    public static let minimumAudioDuration: TimeInterval = 0.25

    /// Pause-aligned chunk ceiling used for long-form runs so dense Korean speech stays safely
    /// below the 256-slot decoder KV cache limit (per FluidAudio 0.18.6 release notes).
    public static let defaultPauseChunkSeconds: Float = 20.0

    public let variant: CohereModelVariant

    public init(variant: CohereModelVariant = .transcribe2Nano) {
        self.variant = variant
    }

    // MARK: - Languages

    /// All 14 languages natively supported by Cohere Transcribe 2.0 / 2.0 Nano.
    public static let supportedLocales: [Locale] = CohereAsrConfig.Language.allCases
        .map { Locale(identifier: $0.rawValue) }

    /// Maps a `Locale` (e.g. `ko-KR`, `en-US`, `zh-Hans`) to `CohereAsrConfig.Language`, or `nil`
    /// to trigger Cohere Transcribe 2.0's built-in automatic language detection (`<|unklang|>`).
    public static func language(for locale: Locale?) -> CohereAsrConfig.Language? {
        guard let code = locale?.language.languageCode?.identifier.lowercased() else {
            return nil
        }
        return CohereAsrConfig.Language(rawValue: code)
    }

    // MARK: - Model Cache & Download

    /// Base FluidAudio cache directory (`~/Library/Application Support/FluidAudio/Models`).
    public static func modelsBaseDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true)
        return appSupport.appendingPathComponent("FluidAudio/Models", isDirectory: true)
    }

    /// Directory containing compiled Core ML bundles and `vocab.json` for `variant`.
    public static func modelDirectory(for variant: CohereModelVariant) throws -> URL {
        try modelsBaseDirectory().appendingPathComponent(
            variant.fluidModel.repo.folderName, isDirectory: true)
    }

    /// True when every required Core ML model file and `vocab.json` is already cached on disk.
    public static func isModelDownloaded(for variant: CohereModelVariant) -> Bool {
        guard let dir = try? modelDirectory(for: variant) else { return false }
        let fm = FileManager.default
        return ModelNames.CohereTranscribe.requiredModels.allSatisfy { name in
            fm.fileExists(atPath: dir.appendingPathComponent(name).path)
        }
    }

    /// Downloads (if absent) and loads Core ML models into the shared in-memory cache.
    public func prepare() async throws {
        _ = try await Self.modelStore.models(for: variant)
    }

    // MARK: - Transcription

    /// Transcribes `fileURL` locally on the Neural Engine and returns plain text + timing stats.
    ///
    /// - Parameters:
    ///   - fileURL: Audio file (WAV/M4A/MP3/etc. resampled to 16 kHz mono via `AudioConverter`).
    ///   - locale: Target language hint, or `nil` for automatic language detection (`<|unklang|>`).
    ///   - style: `.clean` (drops fillers, best for dictation) or `.verbatim`.
    ///   - autoDetectLanguage: Forces `<|unklang|>` even when `locale` is provided.
    public func transcribeText(
        fileURL: URL,
        locale: Locale?,
        style: CohereTranscriptStyle = .clean,
        autoDetectLanguage: Bool = false
    ) async throws -> CohereTranscriptionOutput {
        if let duration = AudioProbe.duration(of: fileURL), duration < Self.minimumAudioDuration {
            Self.log.info("Skipping \(fileURL.lastPathComponent, privacy: .public): shorter than floor")
            return CohereTranscriptionOutput(
                text: "",
                audioDurationSeconds: duration,
                encoderSeconds: 0,
                decoderSeconds: 0,
                totalSeconds: 0,
                cappedWindows: 0)
        }

        let models = try await Self.modelStore.models(for: variant)
        let samples = try AudioConverter().resampleAudioFile(path: fileURL.path)
        let audioDuration = Double(samples.count) / Double(CohereAsrConfig.sampleRate)
        guard audioDuration >= Self.minimumAudioDuration else {
            return CohereTranscriptionOutput(
                text: "",
                audioDurationSeconds: audioDuration,
                encoderSeconds: 0,
                decoderSeconds: 0,
                totalSeconds: 0,
                cappedWindows: 0)
        }

        let resolvedLanguage = autoDetectLanguage ? nil : Self.language(for: locale)
        let pipeline = CoherePipeline()
        let result = try await pipeline.transcribeLong(
            audio: samples,
            models: models,
            language: resolvedLanguage,
            transcriptMode: style.fluidMode,
            chunking: .pauseAligned(maxSeconds: Self.defaultPauseChunkSeconds),
            skipSilentWindows: true,
            maxConcurrency: 1)

        if result.cappedWindows > 0 {
            Self.log.warning(
                "Cohere \(self.variant.rawValue, privacy: .public) hit decoder KV cache cap on \(result.cappedWindows) window(s)"
            )
        }

        return CohereTranscriptionOutput(
            text: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
            audioDurationSeconds: audioDuration,
            encoderSeconds: result.encoderSeconds,
            decoderSeconds: result.decoderSeconds,
            totalSeconds: result.totalSeconds,
            cappedWindows: result.cappedWindows)
    }

    // MARK: - Shared Model Cache

    private static let modelStore = ModelStore()

    private actor ModelStore {
        private var loaded: [CohereModelVariant: CoherePipeline.LoadedModels] = [:]

        func models(for variant: CohereModelVariant) async throws -> CoherePipeline.LoadedModels {
            if let existing = loaded[variant] {
                return existing
            }
            let modelsBase = try CohereTranscriber.modelsBaseDirectory()
            let targetDir = modelsBase.appendingPathComponent(
                variant.fluidModel.repo.folderName, isDirectory: true)
            let needed = Array(ModelNames.CohereTranscribe.requiredModels)
            let fm = FileManager.default
            let missing = needed.filter { !fm.fileExists(atPath: targetDir.appendingPathComponent($0).path) }
            if !missing.isEmpty {
                CohereTranscriber.log.info(
                    "Downloading \(variant.displayName, privacy: .public) to \(targetDir.path, privacy: .public)"
                )
                try await ModelHub.download(variant.fluidModel.repo, to: modelsBase)
            }
            let models = try await CoherePipeline.loadModels(
                encoderDir: targetDir,
                decoderDir: targetDir,
                vocabDir: targetDir,
                model: variant.fluidModel,
                decoderVariant: .v3)
            loaded[variant] = models
            return models
        }
    }
}
