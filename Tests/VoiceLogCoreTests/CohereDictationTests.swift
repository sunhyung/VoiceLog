import FluidAudio
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("Cohere Transcribe 2 & Dictation")
struct CohereDictationTests {

    @Test("supportedLocales mirrors FluidAudio's 14 Cohere languages including Korean and English")
    func supportedLocalesMatchFluidAudio() {
        let codes = Set(
            CohereTranscriber.supportedLocales.compactMap {
                $0.language.languageCode?.identifier.lowercased()
            })
        let expected = Set(CohereAsrConfig.Language.allCases.map(\.rawValue))
        #expect(codes == expected)
        #expect(codes.contains("ko"))
        #expect(codes.contains("en"))
        #expect(codes.contains("ja"))
        #expect(codes.contains("zh"))
        #expect(codes.count == 14)
    }

    @Test("language(for:) maps regional locales and returns nil for unsupported or nil locales")
    func languageMapping() {
        #expect(CohereTranscriber.language(for: Locale(identifier: "ko-KR")) == .korean)
        #expect(CohereTranscriber.language(for: Locale(identifier: "en_US")) == .english)
        #expect(CohereTranscriber.language(for: Locale(identifier: "ja-JP")) == .japanese)
        #expect(CohereTranscriber.language(for: Locale(identifier: "zh-Hans-CN")) == .chinese)
        #expect(CohereTranscriber.language(for: Locale(identifier: "sw-KE")) == nil)
        #expect(CohereTranscriber.language(for: nil) == nil)
    }

    @Test("CohereModelVariant maps to expected FluidAudio checkpoints and repos")
    func modelVariants() {
        #expect(CohereModelVariant.transcribe2Nano.fluidModel == .transcribe2Nano)
        #expect(CohereModelVariant.transcribe2.fluidModel == .transcribe2)
        #expect(CohereModelVariant.transcribe2Nano.fluidModel.repo == .cohereTranscribe2NanoCoreml)
        #expect(CohereModelVariant.transcribe2.fluidModel.repo == .cohereTranscribe2Coreml)
        #expect(CohereModelVariant.transcribe2Nano.estimatedDownloadMB < CohereModelVariant.transcribe2.estimatedDownloadMB)
    }

    @Test("CohereTranscriptionOutput computes real-time factor accurately")
    func realTimeFactorCalculation() {
        let output = CohereTranscriptionOutput(
            text: "안녕하세요",
            audioDurationSeconds: 147.0,
            encoderSeconds: 0.3,
            decoderSeconds: 1.4,
            totalSeconds: 1.7,
            cappedWindows: 0)
        #expect(output.realTimeFactor > 86.0)
        #expect(output.realTimeFactor < 87.0)

        let zero = CohereTranscriptionOutput(
            text: "",
            audioDurationSeconds: 1.0,
            encoderSeconds: 0,
            decoderSeconds: 0,
            totalSeconds: 0,
            cappedWindows: 0)
        #expect(zero.realTimeFactor == 0)
    }

    @Test("DictationSettings decodes legacy payloads without engine or cohereStyle keys")
    func dictationSettingsBackwardsCompatibility() throws {
        let legacyJSON = """
        {
          "keyCode": 96,
          "modifiers": 0,
          "insertionMethod": "paste",
          "restoresPasteboard": false,
          "localeIdentifier": "ko-KR"
        }
        """
        let decoded = try JSONDecoder().decode(
            DictationSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.insertionMethod == .paste)
        #expect(decoded.restoresPasteboard == false)
        #expect(decoded.localeIdentifier == "ko-KR")
        #expect(decoded.engine == .followApp)
        #expect(decoded.cohereStyle == .clean)
    }

    @Test("DictationSettings round-trips Cohere engine and transcript style")
    func dictationSettingsRoundTrip() throws {
        let original = DictationSettings(
            insertionMethod: .clipboard,
            engine: .cohere2Nano,
            cohereStyle: .verbatim)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DictationSettings.self, from: data)
        #expect(decoded == original)
        #expect(decoded.engine.cohereVariant == .transcribe2Nano)
        #expect(DictationEngine.cohere2.cohereVariant == .transcribe2)
        #expect(DictationEngine.followApp.cohereVariant == nil)
    }

    @Test("VocabularyCorrection.apply(to:vocabulary:) rewrites plain Cohere dictation text")
    func vocabularyCorrectionPlainText() {
        let vocab = Vocabulary(
            terms: ["VoiceLog"],
            replacements: [
                VocabularyReplacement(pattern: "기톱", replacement: "GitHub"),
                VocabularyReplacement(pattern: "피아을", replacement: "PR"),
            ])
        let corrected = VocabularyCorrection.apply(
            to: "오늘 기톱에 피아을 올렸습니다", vocabulary: vocab)
        #expect(corrected == "오늘 GitHub에 PR 올렸습니다")
    }
}
