import FluidAudio
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("TranscriptionEngine")
struct TranscriptionEngineTests {

    @Test("every engine is selectable and describes itself")
    func enginesAreDescribed() {
        #expect(TranscriptionEngine.allCases.count == 4)
        for engine in TranscriptionEngine.allCases {
            #expect(!engine.displayName.isEmpty)
            #expect(!engine.summary.isEmpty)
        }
    }

    @Test("raw values are stable, because they are persisted in meta.json and defaults")
    func rawValuesAreStable() {
        #expect(TranscriptionEngine.apple.rawValue == "apple")
        #expect(TranscriptionEngine.whisperLargeV3.rawValue == "whisperLargeV3")
        #expect(TranscriptionEngine.parakeetV3.rawValue == "parakeetV3")
        #expect(TranscriptionEngine.tinyasr.rawValue == "tinyasr")
        #expect(TranscriptionEngine(rawValue: "apple") == .apple)
        #expect(TranscriptionEngine(rawValue: "tinyasr") == .tinyasr)
        #expect(TranscriptionEngine(rawValue: "nonsense") == nil)
    }

    @Test("adding an engine does not disturb the ones already saved in recordings")
    func existingRawValuesUnchanged() throws {
        // A recording written before Parakeet existed still names its engine this way.
        struct Probe: Decodable { let transcriptionEngine: TranscriptionEngine }
        let json = #"{"transcriptionEngine":"whisperLargeV3"}"#

        let probe = try JSONDecoder().decode(Probe.self, from: Data(json.utf8))
        #expect(probe.transcriptionEngine == .whisperLargeV3)
    }
}

@Suite("ParakeetTranscriber")
struct ParakeetTranscriberTests {

    @Test("the language list is available before any model is downloaded")
    func languagesKnownUpFront() {
        // The engine picker renders from this. Were it derived from a loaded model, the list
        // would be empty on first run — and a SwiftUI Picker whose selection is not among its
        // options rewrites the binding, which is how a language nobody chose gets saved.
        #expect(!ParakeetTranscriber.supportedLocales.isEmpty)
        #expect(
            ParakeetTranscriber.supportedLocales.contains { $0.identifier(.bcp47) == "en" })
    }

    /// The model has no tokens for these scripts, so it transliterates instead of transcribing —
    /// "안녕하세요 반갑습니다" comes back as "AnjongaSayoPangapsNida". Listing them offered a
    /// choice that could only produce gibberish, with nothing saying so until the transcript
    /// arrived, so the guard belongs here rather than in a comment.
    @Test("languages the model cannot write are not offered")
    func excludesUnwritableScripts() {
        let offered = Set(ParakeetTranscriber.supportedLocales.map { $0.identifier(.bcp47) })

        #expect(!offered.contains("ko"))
        #expect(!offered.contains("ja"))
        #expect(!offered.contains("zh"))
        // Turkish and Norwegian are Latin-script, so their absence does not show up as a wrong
        // alphabet — the output is merely wrong. Turkish returns "Malhaba" for "Merhaba"; a
        // Norwegian sentence comes back written as Swedish (ø → ö, og → och, fra → från).
        // Being quietly wrong is exactly why neither may be offered: nothing in the transcript
        // signals that the engine was guessing at the language.
        #expect(!offered.contains("tr"))
        #expect(!offered.contains("nb"))
        #expect(!offered.contains("no"))
    }

    /// The list is derived from the library's own enum rather than typed out here. The
    /// hand-written version had drifted in both directions at once — it offered Korean,
    /// Japanese, Chinese and Turkish, which the model cannot produce, while leaving out
    /// Bosnian, Belarusian and Serbian, which it can.
    @Test("the offered languages are exactly the ones the library accepts")
    func listMatchesLibrary() {
        let offered = Set(ParakeetTranscriber.supportedLocales.map { $0.identifier(.bcp47) })
        let accepted = Set(Language.allCases.map(\.rawValue))

        #expect(offered == accepted)
        #expect(offered.contains("bs"))
        #expect(offered.contains("be"))
        #expect(offered.contains("sr"))
    }

    /// The decoder takes a language so it can reject tokens from the wrong alphabet — without
    /// one, a Polish transcript can come back sprinkled with Cyrillic. The hint was never being
    /// passed: `transcribe` accepted a locale and dropped it on the floor.
    @Test("a locale becomes the language hint the decoder expects")
    func mapsLocaleToLanguageHint() {
        #expect(ParakeetTranscriber.language(for: Locale(identifier: "en-US")) == .english)
        #expect(ParakeetTranscriber.language(for: Locale(identifier: "de-DE")) == .german)
        #expect(ParakeetTranscriber.language(for: Locale(identifier: "sr")) == .serbian)
    }

    /// An unsupported language must produce no hint rather than a wrong one: guessing a
    /// neighbour would filter the decoder's tokens to the wrong alphabet entirely.
    @Test("an unsupported language yields no hint at all")
    func unsupportedLocaleHasNoHint() {
        #expect(ParakeetTranscriber.language(for: Locale(identifier: "ko-KR")) == nil)
        #expect(ParakeetTranscriber.language(for: Locale(identifier: "tr-TR")) == nil)
    }

    /// Korean has to stay transcribable somewhere: it is this app's primary language, and
    /// dropping it from one engine must never leave the user with no engine that can do it.
    @Test("Korean is still available on the engines that handle it")
    func koreanRemainsAvailable() async {
        let whisper = await TranscriptionEngine.whisperLargeV3.supportedLocales()

        #expect(whisper.contains { $0.identifier(.bcp47).hasPrefix("ko") })
    }

    @Test("the engine reports its own language list, not another engine's")
    func engineReportsOwnLanguages() async {
        let locales = await TranscriptionEngine.parakeetV3.supportedLocales()

        #expect(locales.count == ParakeetTranscriber.supportedLocales.count)
    }

    @Test("word timings become timed words, in order")
    func convertsWordTimings() {
        let words = ParakeetTranscriber.timedWords(from: [
            .init(word: "hello", startTime: 0.5, endTime: 1.2),
            .init(word: "everyone", startTime: 1.3, endTime: 2.0),
        ])

        #expect(words[0].range.start == 0.5)
        #expect(words[1].range.end == 2.0)
    }

    /// The merger builds a segment by concatenating word texts with no separator, so each word
    /// has to carry its own spacing. FluidAudio hands back bare tokens — it trims them and
    /// strips the `▁` boundary marker itself — and passing those straight through produced
    /// "Helloeveryone.Letusbegin" from a perfectly good English recording.
    @Test("concatenating the words reproduces the sentence")
    func concatenationRestoresSpacing() {
        let words = ParakeetTranscriber.timedWords(from: [
            .init(word: "Hello", startTime: 0.0, endTime: 0.4),
            .init(word: "everyone.", startTime: 0.5, endTime: 0.9),
            .init(word: "Let", startTime: 1.0, endTime: 1.2),
            .init(word: "us", startTime: 1.3, endTime: 1.5),
            .init(word: "begin.", startTime: 1.6, endTime: 2.0),
        ])

        #expect(words.map(\.text).joined() == "Hello everyone. Let us begin.")
    }

    /// The leading word carries no space, so a transcript never opens with one. Segments that
    /// begin further in are trimmed by the merger, which is why only this end needs the care.
    @Test("the first word is not padded")
    func firstWordHasNoLeadingSpace() {
        let words = ParakeetTranscriber.timedWords(from: [
            .init(word: "Hello", startTime: 0.0, endTime: 0.4),
            .init(word: "there", startTime: 0.5, endTime: 0.9),
        ])

        #expect(words[0].text == "Hello")
        #expect(words[1].text == " there")
    }

    /// Dropped words must not leave the spacing to them behind. A blank between two words that
    /// still contributed its separator would put a double space into the transcript.
    @Test("a dropped word takes its spacing with it")
    func droppedWordsLeaveNoGap() {
        let words = ParakeetTranscriber.timedWords(from: [
            .init(word: "  ", startTime: 0.0, endTime: 0.4),
            .init(word: "Hello", startTime: 0.5, endTime: 0.9),
            .init(word: "", startTime: 1.0, endTime: 1.4),
            .init(word: "there", startTime: 1.5, endTime: 1.9),
        ])

        #expect(words.map(\.text).joined() == "Hello there")
    }

    @Test("a word with no duration is dropped, since it overlaps no speaker span")
    func dropsZeroLengthWords() {
        let words = ParakeetTranscriber.timedWords(from: [
            .init(word: "유효", startTime: 0.0, endTime: 0.4),
            .init(word: "없음", startTime: 1.0, endTime: 1.0),
            .init(word: "거꾸로", startTime: 2.0, endTime: 1.5),
        ])

        #expect(words.map(\.text) == ["유효"])
    }

    @Test("blank tokens are dropped and surrounding space is trimmed")
    func trimsAndDropsBlanks() {
        let words = ParakeetTranscriber.timedWords(from: [
            .init(word: "  안녕  ", startTime: 0.0, endTime: 0.5),
            .init(word: "   ", startTime: 0.6, endTime: 1.0),
            .init(word: "", startTime: 1.1, endTime: 1.5),
        ])

        #expect(words.map(\.text) == ["안녕"])
    }
}

@Suite("WhisperTranscriber language mapping")
struct WhisperLanguageTests {

    @Test("a regional locale maps to Whisper's two-letter code")
    func regionalLocaleMapsToLanguageCode() {
        #expect(WhisperTranscriber.whisperLanguageCode(for: Locale(identifier: "ko-KR")) == "ko")
        #expect(WhisperTranscriber.whisperLanguageCode(for: Locale(identifier: "en-US")) == "en")
        #expect(WhisperTranscriber.whisperLanguageCode(for: Locale(identifier: "ja-JP")) == "ja")
    }

    @Test("a bare language identifier maps to itself")
    func bareLanguageMaps() {
        #expect(WhisperTranscriber.whisperLanguageCode(for: Locale(identifier: "ko")) == "ko")
    }

    @Test("an unsupported language is rejected rather than silently guessed")
    func unsupportedLanguageIsRejected() {
        // Klingon has an ISO code but Whisper does not speak it.
        #expect(WhisperTranscriber.whisperLanguageCode(for: Locale(identifier: "tlh")) == nil)
    }

    @Test("Korean and English are among the supported locales")
    func koreanIsSupported() {
        let codes = WhisperTranscriber.supportedLocales.compactMap {
            $0.language.languageCode?.identifier
        }
        #expect(codes.contains("ko"))
        #expect(codes.contains("en"))
    }
}

@Suite("TinyASRTranscriber")
struct TinyASRTranscriberTests {

    @Test("Korean and English are supported with the expected model packs")
    func koreanAndEnglishPacks() {
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "ko-KR")) == "ko")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "en-US")) == "en")
        #expect(TinyASRTranscriber.modelPack(for: "ko") == "ko.tzf")
        #expect(TinyASRTranscriber.modelPack(for: "en") == "en-ru-uk.tzf")
    }

    @Test("script and variant locales map to the codes TinyASR accepts")
    func variantLanguageCodes() {
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "zh-Hans")) == "zh-Hans")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "zh-Hant-TW")) == "zh-Hant")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "sr-Latn")) == "sr_latn")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "uz-Cyrl")) == "uz-Cyrl")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "nb")) == "no-Bokmål")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "nn")) == "no-Nynorsk")
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "ckb")) == "ku-Sorani")
    }

    @Test("an unsupported language is rejected instead of silently guessed")
    func unsupportedLanguageRejected() {
        #expect(TinyASRTranscriber.languageCode(for: Locale(identifier: "tlh")) == nil)
        #expect(!TinyASRTranscriber.supportedLocales.isEmpty)
        #expect(
            TinyASRTranscriber.supportedLocales.contains { $0.identifier(.bcp47) == "ko" })
    }

    @Test("helper words keep the join flag's spacing")
    func helperWordSpacing() {
        let words = TinyASRTranscriber.timedWords(from: [
            .init(text: "사람", start: 0.0, end: 0.2, join: false),
            .init(text: "이", start: 0.2, end: 0.3, join: true),
            .init(text: "다", start: 0.4, end: 0.5, join: false),
            .init(text: "Hello", start: 1.0, end: 1.2, join: false),
        ])

        #expect(words.map(\.text).joined() == "사람이 다 Hello")
        #expect(words[0].range.start == 0.0)
        #expect(words[3].range.end == 1.2)
    }
}

@Suite("Recording schema compatibility")
struct RecordingSchemaTests {

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    @Test("a recording saved before the engine setting existed still decodes")
    func legacyRecordingDecodes() throws {
        let legacy = """
            {
              "id": "00000000-0000-0000-0000-000000000000",
              "title": "이전 녹음",
              "createdAt": "2026-07-21T13:00:00Z",
              "duration": 60,
              "localeIdentifier": "ko-KR",
              "speakers": [],
              "segments": []
            }
            """

        let recording = try Self.decoder.decode(Recording.self, from: Data(legacy.utf8))

        #expect(recording.transcriptionEngine == nil)
        #expect(recording.title == "이전 녹음")
        #expect(recording.localeIdentifier == "ko-KR")
    }

    @Test("the engine round-trips through JSON")
    func engineRoundTrips() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let original = Recording(
            title: "엔진 기록",
            localeIdentifier: "ko-KR",
            transcriptionEngine: .whisperLargeV3)

        let decoded = try Self.decoder.decode(
            Recording.self, from: try encoder.encode(original))

        #expect(decoded.transcriptionEngine == .whisperLargeV3)
    }
}
