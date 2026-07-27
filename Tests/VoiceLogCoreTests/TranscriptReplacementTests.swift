import Foundation
import Testing

@testable import VoiceLogCore

private func segments(_ texts: [String]) -> [TranscriptSegment] {
    texts.enumerated().map { index, text in
        TranscriptSegment(
            track: .system, speakerID: "system-1",
            range: TimeRange(start: Double(index), end: Double(index) + 1),
            text: text, isFinal: true)
    }
}

@Suite("TranscriptReplacement.matches")
struct TranscriptReplacementMatchTests {

    @Test("every occurrence is found, including several in one segment")
    func findsEveryOccurrence() {
        let input = segments(["오토웨어 팀과 오토웨어 일정", "다른 이야기"])

        let found = TranscriptReplacement.matches(of: "오토웨어", in: input)

        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.segmentID == input[0].id })
    }

    /// Counting before replacing is what lets someone see how much a change will touch. A search
    /// that found nothing has to say so rather than report an empty success.
    @Test("a term that does not occur is reported as no matches")
    func reportsNoMatches() {
        #expect(TranscriptReplacement.matches(of: "없는말", in: segments(["안녕하세요"])).isEmpty)
    }

    /// Searching for nothing would otherwise match at every position in the transcript.
    @Test("an empty search finds nothing")
    func emptySearchFindsNothing() {
        #expect(TranscriptReplacement.matches(of: "", in: segments(["안녕하세요"])).isEmpty)
        #expect(TranscriptReplacement.matches(of: "   ", in: segments(["안녕하세요"])).isEmpty)
    }

    /// Case-insensitive by default, because someone hunting a product name should not have to
    /// guess how the recogniser capitalised it.
    @Test("matching ignores case unless asked not to")
    func caseInsensitiveByDefault() {
        let input = segments(["Kakao 와 KAKAO 이야기"])

        #expect(TranscriptReplacement.matches(of: "kakao", in: input).count == 2)
        #expect(
            TranscriptReplacement.matches(of: "kakao", in: input, caseSensitive: true).isEmpty)
    }
}

@Suite("TranscriptReplacement.replacing")
struct TranscriptReplacementApplyTests {

    @Test("every occurrence is replaced")
    func replacesEveryOccurrence() {
        let input = segments(["오토웨어 팀과 오토웨어 일정", "다른 이야기"])

        let result = TranscriptReplacement.replacing("오토웨어", with: "오토에버", in: input)

        #expect(result[0].text == "오토에버 팀과 오토에버 일정")
        #expect(result[1].text == "다른 이야기")
    }

    /// A replacement must disturb nothing else about a segment. Timings and speaker are what the
    /// transcript is built on, and identity is what the UI tracks selection by.
    @Test("timing, speaker and identity survive a replacement")
    func preservesEverythingElse() {
        let input = segments(["오토웨어 팀"])

        let result = TranscriptReplacement.replacing("오토웨어", with: "오토에버", in: input)

        #expect(result[0].id == input[0].id)
        #expect(result[0].range == input[0].range)
        #expect(result[0].speakerID == input[0].speakerID)
        #expect(result[0].track == input[0].track)
    }

    /// Deleting a term is a replacement with nothing, and has to be allowed — the alternative is
    /// making the user replace it with a space and tidy up afterwards.
    @Test("replacing with nothing deletes the term")
    func replacingWithNothingDeletes() {
        let result = TranscriptReplacement.replacing(
            "어, ", with: "", in: segments(["어, 그러니까 어, 시작하죠"]))

        #expect(result[0].text == "그러니까 시작하죠")
    }

    /// Case-insensitive matching must not also rewrite the case of what it keeps: only the
    /// matched run changes, and the text around it stays exactly as it was.
    @Test("only the matched run changes, whatever its case")
    func replacesRegardlessOfCase() {
        let result = TranscriptReplacement.replacing(
            "kakao", with: "카카오", in: segments(["Kakao 와 KAKAO 는 같다"]))

        #expect(result[0].text == "카카오 와 카카오 는 같다")
    }

    /// A replacement that contains the search term would never terminate if it were applied to
    /// its own output; one pass over the original text is what prevents that.
    @Test("a replacement containing the search term is applied once")
    func doesNotReapplyToItsOwnOutput() {
        let result = TranscriptReplacement.replacing(
            "회의", with: "정기 회의", in: segments(["회의 시작"]))

        #expect(result[0].text == "정기 회의 시작")
    }

    @Test("an empty search changes nothing")
    func emptySearchIsANoOp() {
        let input = segments(["안녕하세요"])

        #expect(TranscriptReplacement.replacing("", with: "X", in: input) == input)
    }
}
