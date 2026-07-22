import Foundation
import Testing

@testable import VoiceLogCore

@Suite("TranscriptionEngine")
struct TranscriptionEngineTests {

    @Test("every engine is selectable and describes itself")
    func enginesAreDescribed() {
        #expect(TranscriptionEngine.allCases.count == 2)
        for engine in TranscriptionEngine.allCases {
            #expect(!engine.displayName.isEmpty)
            #expect(!engine.summary.isEmpty)
        }
    }

    @Test("raw values are stable, because they are persisted in meta.json and defaults")
    func rawValuesAreStable() {
        #expect(TranscriptionEngine.apple.rawValue == "apple")
        #expect(TranscriptionEngine.whisperLargeV3.rawValue == "whisperLargeV3")
        #expect(TranscriptionEngine(rawValue: "apple") == .apple)
        #expect(TranscriptionEngine(rawValue: "nonsense") == nil)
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
