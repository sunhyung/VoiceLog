import AVFoundation
import FluidAudio
import Foundation
import OSLog

/// NVIDIA Parakeet TDT, run on the Neural Engine through FluidAudio.
///
/// Added because it is dramatically faster than Whisper for the same job — a long meeting that
/// Whisper chews through in minutes comes back in a fraction of that — and because the
/// dependency was already here: FluidAudio ships this alongside the diarizer this app has used
/// all along, so it costs no new package, only a model download.
///
/// Not a replacement for Whisper, and not usable for Korean at all — see `supportedLocales`.
/// It covers European languages; for Korean, Japanese or Chinese the choice is between Whisper
/// and Apple's recogniser.
public struct ParakeetTranscriber: Transcribing {

    private static let log = Logger(subsystem: "app.voicelog", category: "ParakeetTranscriber")

    public init() {}

    // MARK: - Languages

    /// Languages the v3 multilingual model handles.
    ///
    /// Taken from FluidAudio's own `Language`, which is the set its decoder accepts as a hint —
    /// so the picker cannot offer something the engine then refuses. It is an enum rather than
    /// anything loaded from disk, so the list is still there before a single byte is
    /// downloaded: a list that only appeared after a large fetch would leave the picker empty
    /// on first run, which is how a SwiftUI Picker once persisted a language nobody chose.
    ///
    /// The hand-written list this replaces had drifted in both directions at once, offering
    /// four languages the model cannot produce and omitting three it can.
    ///
    /// Korean, Japanese and Chinese were offered and are not supported: the model has no tokens
    /// for those scripts, so it transliterates instead of transcribing — not merely inaccurate
    /// but unreadable. Measured, one sentence each:
    ///
    ///     ko  안녕하세요 반갑습니다      → "AnjongaSayoPangapsNida"
    ///     ja  こんにちは。会議を始めます   → "Konnichiwa,kyoba,kaigiohajimemas"
    ///     zh  你好，今天我们开始开会      → "NiHao,XinTianwomanKaiShuKaiHui"
    ///
    /// Turkish and Norwegian were offered too. Being Latin-script they fail less visibly, so
    /// the enum rather than the output is what settles them — but the output agrees. Turkish
    /// returned "Malhaba" for "Merhaba", with ı ğ ş simply absent. Norwegian came back as
    /// Swedish:
    ///
    ///     nb  …begynner møtet nå og deler … fra forrige uke.
    ///      →  …begynner möten och delar … från förje yke.
    ///
    /// ø became ö, og became och, fra became från. A language the model was not trained on is
    /// absorbed by its nearest neighbour, which is worse than gibberish for being quiet about
    /// it — the transcript looks fine until someone reads it.
    ///
    /// The enum predicts this well: its members transcribe exactly. Croatian returned "Dobar
    /// dan, počinjemo današnji sastanak tima." unchanged, and Ukrainian likewise in Cyrillic.
    /// Bosnian, Belarusian and Serbian were missing from the old list and are included now on
    /// the strength of that, though no voice was available here to measure them directly.
    public static let supportedLocales: [Locale] = Language.allCases
        .map { Locale(identifier: $0.rawValue) }

    /// The language hint for `locale`, or `nil` when this engine does not handle it.
    ///
    /// Region is discarded: the model distinguishes languages, not locales, so `de-DE`, `de-AT`
    /// and `de` are all the same to it.
    static func language(for locale: Locale) -> Language? {
        guard let code = locale.language.languageCode?.identifier.lowercased() else { return nil }
        return Language(rawValue: code)
    }

    // MARK: - Transcribing

    public func prepare(for locale: Locale) async throws {
        _ = try await Self.models()
    }

    /// Shortest clip FluidAudio will accept, by its own contract: below this it fails with
    /// "Invalid audio data provided. Must be at least 300ms of 16kHz audio."
    public static let minimumAudioDuration: TimeInterval = 0.3

    public func transcribe(fileURL: URL, locale: Locale) async throws -> [TimedWord] {
        // Checked here so a clip too short to transcribe means the same thing on every engine.
        // Apple's recogniser and Whisper both return nothing for one; letting this one throw
        // instead made a recording fail outright on Parakeet that was merely empty on the other
        // two. Either way the transcript view is what explains the length to the user.
        if let duration = AudioProbe.duration(of: fileURL), duration < Self.minimumAudioDuration {
            Self.log.info(
                "Skipping \(fileURL.lastPathComponent, privacy: .public): shorter than Parakeet's floor"
            )
            return []
        }

        let models = try await Self.models()
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        defer { Task { await manager.cleanup() } }

        // The decoder carries state across chunks of one file, so it belongs to this
        // transcription and must not be shared between files.
        var decoderState = try TdtDecoderState()
        // The hint lets the decoder reject tokens from the wrong alphabet — without it a Polish
        // transcript can come back sprinkled with Cyrillic. This was accepting a locale and
        // dropping it on the floor, leaving that guard switched off for every transcription.
        let result = try await manager.transcribe(
            fileURL, decoderState: &decoderState, language: Self.language(for: locale))

        guard let tokenTimings = result.tokenTimings, !tokenTimings.isEmpty else {
            // Text without timings cannot be attributed to a speaker, and attributed text is
            // this app's entire output — so an untimed result is no result.
            Self.log.error("Parakeet returned no token timings; dropping transcript")
            return []
        }

        return Self.timedWords(from: buildWordTimings(from: tokenTimings))
    }

    /// Converts FluidAudio's word timings into this app's own type.
    ///
    /// Each word carries the space that precedes it, because `TranscriptMerger` builds a
    /// segment by concatenating word texts with no separator of its own — the same convention
    /// Whisper's words already satisfy, since Whisper hands back its original substrings.
    /// FluidAudio does not: `buildWordTimings` trims every word and strips the `▁` boundary
    /// marker, so the words arrive bare. Passing them straight through turned a perfectly good
    /// English recording into "Helloeveryone.Letusbegin".
    ///
    /// The separator is added after the unusable words are discarded, so a dropped blank takes
    /// its spacing with it instead of leaving a double space behind.
    ///
    /// Empty and zero-length words are dropped: the merger assigns each word to the speaker
    /// span it overlaps most, and a word with no duration overlaps nothing.
    static func timedWords(from timings: [WordTiming]) -> [TimedWord] {
        let usable: [(text: String, range: TimeRange)] = timings.compactMap { timing in
            let text = timing.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, timing.endTime > timing.startTime else { return nil }
            return (text, TimeRange(start: timing.startTime, end: timing.endTime))
        }

        return usable.enumerated().map { index, word in
            // The first word is left bare so a transcript never opens with a space. Segments
            // that begin further in do pick one up, and the merger trims those.
            TimedWord(text: index == 0 ? word.text : " " + word.text, range: word.range)
        }
    }

    // MARK: - Models

    /// Downloaded once, then reused. Shared across transcriptions because the models are large
    /// and loading them per file would eat the runtime this engine exists to save.
    private static let modelStore = ModelStore()

    private static func models() async throws -> AsrModels {
        try await modelStore.models()
    }

    private actor ModelStore {
        private var loaded: AsrModels?

        func models() async throws -> AsrModels {
            if let loaded { return loaded }
            let models = try await AsrModels.downloadAndLoad(version: .v3)
            loaded = models
            return models
        }
    }
}
