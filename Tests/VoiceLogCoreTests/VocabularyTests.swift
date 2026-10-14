import Foundation
import Testing

@testable import VoiceLogCore

@Suite("Vocabulary")
struct VocabularyTests {

    @Test("terms are kept in the order the user entered them")
    func preservesOrder() {
        let vocabulary = Vocabulary(terms: ["카카오톡", "홍길동", "온보딩"])

        #expect(vocabulary.phrases == ["카카오톡", "홍길동", "온보딩"])
    }

    /// Typed by hand into a text field, so surrounding space is a slip rather than something to
    /// bias the recogniser toward.
    @Test("surrounding whitespace and blank entries are discarded")
    func cleansEntries() {
        let vocabulary = Vocabulary(terms: ["  카카오톡 ", "", "   ", "홍길동"])

        #expect(vocabulary.phrases == ["카카오톡", "홍길동"])
    }

    /// A term repeated in the prompt spends the budget twice and biases nothing extra.
    @Test("duplicates are dropped, keeping the first spelling")
    func dropsDuplicates() {
        let vocabulary = Vocabulary(terms: ["Kakao", "홍길동", "kakao", "KAKAO"])

        #expect(vocabulary.phrases == ["Kakao", "홍길동"])
    }

    @Test("an empty vocabulary has no phrases at all")
    func emptyIsEmpty() {
        #expect(Vocabulary(terms: []).phrases.isEmpty)
        #expect(Vocabulary(terms: ["   "]).phrases.isEmpty)
    }

    /// Stored settings must survive an app update, and identifiers stay stable so a term can be
    /// edited in place rather than removed and re-added.
    @Test("a vocabulary survives a round trip through storage")
    func roundTrips() throws {
        let vocabulary = Vocabulary(
            terms: ["카카오톡", "홍길동"],
            replacements: [VocabularyReplacement(pattern: "기톱", replacement: "GitHub")])

        let data = try JSONEncoder().encode(vocabulary)
        let decoded = try JSONDecoder().decode(Vocabulary.self, from: data)

        #expect(decoded == vocabulary)
        #expect(decoded.entries.map(\.id) == vocabulary.entries.map(\.id))
        #expect(decoded.replacements.count == 1)
        #expect(decoded.replacements[0].pattern == "기톱")
        #expect(decoded.replacements[0].replacement == "GitHub")
    }

    @Test("backwards compatibility: decodes legacy json without replacements")
    func decodesLegacyJSON() throws {
        let legacyJSON = """
        {"entries": [{"id": "00000000-0000-0000-0000-000000000001", "text": "카카오톡"}]}
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(Vocabulary.self, from: legacyJSON)
        #expect(decoded.phrases == ["카카오톡"])
        #expect(decoded.replacements.isEmpty)
    }

    @Test("replacement patterns are cleaned and deduplicated")
    func cleansReplacements() {
        let rules = [
            VocabularyReplacement(pattern: "  기톱 ", replacement: " GitHub "),
            VocabularyReplacement(pattern: "기톱", replacement: "Git"),
            VocabularyReplacement(pattern: "", replacement: "None")
        ]
        let vocabulary = Vocabulary(terms: [], replacements: rules)
        let active = vocabulary.activeReplacements

        #expect(active.count == 1)
        #expect(active[0].pattern == "기톱")
        #expect(active[0].replacement == "GitHub")
    }
}

@Suite("VocabularyPrompt")
struct VocabularyPromptTests {

    /// Whisper takes a plain run of context rather than a structured list, and biases what it
    /// hears toward the words in it.
    @Test("the prompt is the terms as a readable list")
    func buildsList() {
        let prompt = VocabularyPrompt.text(for: ["카카오톡", "홍길동", "온보딩"])

        #expect(prompt == "카카오톡, 홍길동, 온보딩")
    }

    /// No terms must mean no prompt rather than an empty one: an empty prompt still costs the
    /// decoder a token slot while biasing it toward nothing.
    @Test("no terms produce no prompt")
    func noTermsNoPrompt() {
        #expect(VocabularyPrompt.text(for: []) == nil)
    }

    /// WhisperKit keeps the *last* stretch of a prompt and silently drops the rest, so an
    /// over-long list would quietly discard whatever the user typed first — the terms they are
    /// most likely to care about. Trimming here keeps the earliest ones instead, and the two
    /// ends disagreeing is the point.
    @Test("an over-long list is trimmed from the end, keeping the earliest terms")
    func trimsFromTheEnd() {
        let many = (1...500).map { "용어\($0)" }

        let prompt = VocabularyPrompt.text(for: many, characterLimit: 30)

        #expect(prompt?.hasPrefix("용어1, 용어2") == true)
        #expect(prompt?.contains("용어500") == false)
        #expect((prompt?.count ?? .max) <= 30)
    }

    /// A term longer than the whole budget cannot be halved — half a name biases the recogniser
    /// toward something nobody said.
    @Test("a term that cannot fit is left out rather than cut in half")
    func neverSplitsATerm() {
        let prompt = VocabularyPrompt.text(for: ["짧은말", "아주아주아주긴전문용어입니다"], characterLimit: 10)

        #expect(prompt == "짧은말")
    }
}
