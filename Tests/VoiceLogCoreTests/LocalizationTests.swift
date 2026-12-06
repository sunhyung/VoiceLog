import Foundation
import Testing
@testable import VoiceLogCore

@Suite("Localization")
struct LocalizationTests {

    @Test("Korean and English Localizable.strings have 100% key parity and non-empty values")
    func stringsTableParity() throws {
        let koURL = try #require(
            L10n.bundle(for: "ko").url(forResource: "Localizable", withExtension: "strings"))
        let enURL = try #require(
            L10n.bundle(for: "en").url(forResource: "Localizable", withExtension: "strings"))

        let koDict = try #require(NSDictionary(contentsOf: koURL) as? [String: String])
        let enDict = try #require(NSDictionary(contentsOf: enURL) as? [String: String])

        #expect(!koDict.isEmpty)
        #expect(Set(koDict.keys) == Set(enDict.keys))

        for (key, koValue) in koDict {
            #expect(!koValue.isEmpty, "Empty Korean value for key: \(key)")
            let enValue = try #require(enDict[key], "Missing English value for key: \(key)")
            #expect(!enValue.isEmpty, "Empty English value for key: \(key)")
        }
    }

    @Test("Korean and English format specifiers match for parameterized strings")
    func formatSpecifierParity() throws {
        let koURL = try #require(
            L10n.bundle(for: "ko").url(forResource: "Localizable", withExtension: "strings"))
        let enURL = try #require(
            L10n.bundle(for: "en").url(forResource: "Localizable", withExtension: "strings"))

        let koDict = try #require(NSDictionary(contentsOf: koURL) as? [String: String])
        let enDict = try #require(NSDictionary(contentsOf: enURL) as? [String: String])

        let regex = try NSRegularExpression(pattern: #"%(\d+\$)?0?\d*[@d]"#)
        func specifiers(in text: String) -> [String] {
            let ns = text as NSString
            return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
                .map { ns.substring(with: $0.range) }
        }

        for (key, koValue) in koDict {
            guard let enValue = enDict[key] else { continue }
            #expect(
                specifiers(in: koValue) == specifiers(in: enValue),
                "Format specifier mismatch for key '\(key)'")
        }
    }

    @Test("task-local language switches VoiceLogCore labels, errors, prompts, and exports")
    func runtimeLanguageSwitching() {
        L10n.$taskLanguage.withValue(.korean) {
            #expect(MeetingMode.remote.displayName == "원격 회의")
            #expect(TranscriptionEngine.apple.displayName == "Apple 음성 인식")
            #expect(LLMProvider.ollama.displayName == "Ollama (로컬)")
            #expect(PromptLibrary.builtIns.first?.title == "회의 요약")
            #expect(Speaker.localUser().displayName == "나")
            #expect(LLMError.emptyResponse.errorDescription == "모델이 빈 응답을 반환했습니다.")
        }

        L10n.$taskLanguage.withValue(.english) {
            #expect(MeetingMode.remote.displayName == "Remote Call")
            #expect(TranscriptionEngine.apple.displayName == "Apple Speech")
            #expect(LLMProvider.ollama.displayName == "Ollama (Local)")
            #expect(PromptLibrary.builtIns.first?.title == "Meeting Summary")
            #expect(Speaker.localUser().displayName == "Me")
            #expect(LLMError.emptyResponse.errorDescription == "The model returned an empty response.")
            #expect(L10n.tr("%d명", 4) == "4 people")
            #expect(L10n.tr("참석자 %d", 2) == "Speaker 2")

            let empty = Recording(title: "Standup", localeIdentifier: "en-US")
            let md = MarkdownExporter.export(empty)
            #expect(md.contains("- **Date**:"))
            #expect(md.contains("- **Duration**:"))
            #expect(md.contains("_No transcript available._"))
        }
    }
}
