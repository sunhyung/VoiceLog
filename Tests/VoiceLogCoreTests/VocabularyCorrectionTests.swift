import Foundation
import Testing

@testable import VoiceLogCore

private func words(_ pairs: [(String, Double, Double)]) -> [TimedWord] {
    pairs.map { TimedWord(text: $0.0, range: TimeRange(start: $0.1, end: $0.2)) }
}

@Suite("VocabularyCorrection")
struct VocabularyCorrectionTests {

    /// The failure this exists for. Whisper heard an uncommon surname as an ordinary word; the
    /// jamo differ by a single letter, which is exactly the near-miss a glossary can settle and
    /// nobody wants to fix by hand in every recording.
    @Test("a misheard name is corrected to the vocabulary spelling")
    func correctsMisheardName() {
        let input = words([("진행", 0.0, 0.4), ("상황은", 0.5, 0.9), ("나무진", 1.0, 1.4)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["남우진"]))

        #expect(result.map(\.text) == ["진행", "상황은", "남우진"])
    }

    /// The other half of the same failure: the recogniser split a coined name into two ordinary
    /// words. Matching one word at a time would never see it, so runs of words are considered.
    @Test("a term split across two words is rejoined")
    func rejoinsSplitTerm() {
        let input = words([("하늘", 0.0, 0.4), ("봄", 0.5, 0.8), ("프로젝트", 0.9, 1.5)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["하늘봄"]))

        #expect(result.map(\.text) == ["하늘봄", "프로젝트"])
    }

    /// Timings are the reason this runs after transcription rather than before it, so a
    /// rejoined term has to span the words it replaced — start of the first, end of the last.
    @Test("a rejoined term covers the span of the words it replaced")
    func rejoinedTermKeepsTiming() {
        let input = words([("하늘", 0.0, 0.4), ("봄", 0.5, 0.8)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["하늘봄"]))

        #expect(result.count == 1)
        #expect(result[0].range.start == 0.0)
        #expect(result[0].range.end == 0.8)
    }

    /// Found on a real recording, and the worst kind of failure this can have: the recogniser
    /// had "DB 스키마" exactly right and a glossary containing 스키마 deleted the DB.
    ///
    /// Joining the two words gives "DB스키마", and the two Latin letters are the only difference
    /// against 스키마 — enough to land on the threshold, so the span matched and both words were
    /// replaced by the single term. A missed correction is visible to the reader; a word the
    /// speaker said, silently removed, is not.
    ///
    /// Rejoining exists for a term the recogniser split, where every word is part of the term.
    /// DB is not part of 스키마, and the test for that is whether dropping it costs anything.
    @Test("a correct word before a term is not swallowed into it")
    func keepsWordPrecedingTerm() {
        let input = words([("DB", 0.0, 0.3), (" 스키마", 0.4, 0.9), (" 배포", 1.0, 1.4)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["스키마"]))

        #expect(result.map(\.text) == ["DB", " 스키마", " 배포"])
    }

    /// The same shape in Hangul, so the guard is not merely about Latin letters: 배포 is a word
    /// of its own and has no business being absorbed into the term that follows it.
    @Test("a Hangul word before a term is not swallowed either")
    func keepsHangulWordPrecedingTerm() {
        let input = words([("배포", 0.0, 0.4), (" 스키마", 0.5, 1.0)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["스키마"]))

        #expect(result.map(\.text) == ["배포", " 스키마"])
    }

    /// A correction that fired on anything vaguely similar would rewrite the meeting. An
    /// unrelated word has to survive untouched even with a vocabulary loaded.
    @Test("an unrelated word is left alone")
    func leavesUnrelatedWordsAlone() {
        let input = words([("회의를", 0.0, 0.5), ("시작하겠습니다", 0.6, 1.4)])

        let result = VocabularyCorrection.apply(
            input, vocabulary: Vocabulary(terms: ["남우진", "하늘봄", "온보딩"]))

        #expect(result.map(\.text) == ["회의를", "시작하겠습니다"])
    }

    /// Short words are where fuzzy matching does the most damage: at two or three letters, half
    /// the language is one edit away from the other half.
    @Test("a short word is not rewritten on a loose resemblance")
    func doesNotRewriteShortWords() {
        let input = words([("네", 0.0, 0.2), ("말", 0.3, 0.5)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["넷", "맘"]))

        #expect(result.map(\.text) == ["네", "말"])
    }

    /// An exact match is already right, and rewriting it would be a no-op that risks changing
    /// spacing or timings for nothing.
    @Test("a word that already matches is untouched")
    func exactMatchIsUntouched() {
        let input = words([("남우진", 0.0, 0.5)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["남우진"]))

        #expect(result.map(\.text) == ["남우진"])
        #expect(result[0].range.end == 0.5)
    }

    /// Leading spaces are how a transcript's words carry their own spacing, and a correction
    /// that dropped them would run the sentence together.
    @Test("the spacing a word carried is preserved")
    func preservesLeadingSpace() {
        let input = words([("진행", 0.0, 0.4), (" 나무진", 0.5, 0.9)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["남우진"]))

        #expect(result.map(\.text) == ["진행", " 남우진"])
    }

    /// Korean attaches particles and copulas to the noun, so a transcript almost never holds a
    /// term on its own. Comparing whole words put "이선영입니다" at 0.47 against "이선형" — the
    /// name differs by one jamo, but the "입니다" hanging off it drowned that out. The term is
    /// matched against the front of the word and the ending is kept.
    @Test("a term is recognised with a copula attached")
    func matchesAcrossCopula() {
        let input = words([("안녕하세요.", 0.0, 0.8), ("이선영입니다.", 0.9, 1.8)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary(terms: ["이선형"]))

        #expect(result.map(\.text) == ["안녕하세요.", "이선형입니다."])
    }

    /// The same failure with a particle instead, and split across two words: "현대 오토웨어에서"
    /// scored 0.72 against "현대오토에버" — just under the bar, entirely because of the "에서".
    @Test("a split term is recognised with a particle attached")
    func matchesSplitTermAcrossParticle() {
        let input = words([("현대", 0.0, 0.4), ("오토웨어에서", 0.5, 1.2), ("저희", 1.3, 1.6)])

        let result = VocabularyCorrection.apply(
            input, vocabulary: Vocabulary(terms: ["현대오토에버"]))

        #expect(result.map(\.text) == ["현대오토에버에서", "저희"])
    }

    /// Matching the front of a word must not become licence to rewrite anything that merely
    /// starts alike. An ordinary word resembling nothing in the glossary stays put.
    @Test("a prefix match does not drag an unrelated word into a rewrite")
    func prefixMatchStaysConservative() {
        let input = words([("시연하려고", 0.0, 0.8), ("합니다.", 0.9, 1.4)])

        let result = VocabularyCorrection.apply(
            input, vocabulary: Vocabulary(terms: ["이선형", "현대오토에버"]))

        #expect(result.map(\.text) == ["시연하려고", "합니다."])
    }

    @Test("an empty vocabulary changes nothing")
    func emptyVocabularyIsANoOp() {
        let input = words([("하늘", 0.0, 0.4), ("봄", 0.5, 0.8)])

        let result = VocabularyCorrection.apply(input, vocabulary: Vocabulary())

        #expect(result == input)
    }

    @Test("explicit replacement replaces single word with particle attachment")
    func replacesSingleWordWithParticle() {
        let input = words([("기톱에서", 0.0, 0.4), (" 코드", 0.5, 0.8), (" 리뷰", 0.9, 1.2)])
        let vocab = Vocabulary(
            terms: [],
            replacements: [VocabularyReplacement(pattern: "기톱", replacement: "GitHub")])

        let result = VocabularyCorrection.apply(input, vocabulary: vocab)

        #expect(result.map(\.text) == ["GitHub에서", " 코드", " 리뷰"])
        #expect(result[0].range.start == 0.0)
        #expect(result[0].range.end == 0.4)
    }

    @Test("explicit replacement handles multi-word pattern and preserves timing")
    func replacesMultiWordPattern() {
        let input = words([("티비", 0.0, 0.3), (" 스키마를", 0.4, 0.9), (" 수정합니다", 1.0, 1.5)])
        let vocab = Vocabulary(
            terms: [],
            replacements: [VocabularyReplacement(pattern: "티비 스키마", replacement: "DB 스키마")])

        let result = VocabularyCorrection.apply(input, vocabulary: vocab)

        #expect(result.count == 2)
        #expect(result[0].text == "DB 스키마를")
        #expect(result[0].range.start == 0.0)
        #expect(result[0].range.end == 0.9)
        #expect(result[1].text == " 수정합니다")
    }

    @Test("two-tier correction applies explicit replacement first and fuzzy jamo matching second")
    func twoTierCorrection() {
        let input = words([
            ("기톱에", 0.0, 0.4),
            (" 나무진님이", 0.5, 1.0),
            (" 피아을을", 1.1, 1.5),
            (" 올렸습니다", 1.6, 2.0)
        ])
        let vocab = Vocabulary(
            terms: ["남우진"],
            replacements: [
                VocabularyReplacement(pattern: "기톱", replacement: "GitHub"),
                VocabularyReplacement(pattern: "피아을", replacement: "PR")
            ])

        let result = VocabularyCorrection.apply(input, vocabulary: vocab)

        #expect(result.map(\.text) == ["GitHub에", " 남우진님이", " PR을", " 올렸습니다"])
    }
}
