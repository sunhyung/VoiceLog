import Foundation
import Testing

@testable import VoiceLogCore

private func segment(
    _ speakerID: String, _ start: Double, _ end: Double, _ text: String
) -> TranscriptSegment {
    TranscriptSegment(
        track: .system, speakerID: speakerID,
        range: TimeRange(start: start, end: end), text: text, isFinal: true)
}

@Suite("TranscriptAttribution")
struct TranscriptAttributionTests {

    /// The recogniser cuts at pauses, not at speaker changes, so one person answering for a
    /// minute arrives as several segments. Counting those as turns would report speaker churn
    /// where there is only breathing.
    @Test("consecutive segments from one speaker are one turn")
    func joinsConsecutiveSegments() {
        let turns = TranscriptAttribution.turns(in: [
            segment("system-1", 0, 5, "첫 문장입니다"),
            segment("system-1", 5, 9, "이어서 말합니다"),
            segment("system-2", 9, 12, "다른 사람입니다"),
        ])

        #expect(turns.count == 2)
        #expect(turns[0].text == "첫 문장입니다 이어서 말합니다")
        #expect(turns[0].range.start == 0)
        #expect(turns[0].range.end == 9)
        #expect(turns[1].speakerID == "system-2")
    }

    /// Segments arrive in whatever order the tracks were merged, and a turn built from an
    /// unsorted list would join the wrong neighbours.
    @Test("segments out of order are sorted before joining")
    func sortsBeforeJoining() {
        let turns = TranscriptAttribution.turns(in: [
            segment("system-2", 9, 12, "나중"),
            segment("system-1", 0, 5, "먼저"),
        ])

        #expect(turns.map(\.speakerID) == ["system-1", "system-2"])
    }

    /// The three shapes taken from the real meeting: a determiner, a particle, and an adnominal
    /// ending. Each leaves the sentence needing the next word, so a speaker change straight
    /// after it did not happen where the speaker stopped.
    @Test("a turn ending mid-grammar is flagged")
    func flagsDanglingEndings() {
        #expect(TranscriptAttribution.breaksOffMidSentence("진행하려고 합니다. 어떤"))
        #expect(TranscriptAttribution.breaksOffMidSentence("일단은 코멘트를"))
        #expect(TranscriptAttribution.breaksOffMidSentence("사람들이 가져가서 그거를 개발하는"))
    }

    /// The bar that matters. An earlier version asked only whether the text ended in sentence
    /// punctuation and called 52% of a real meeting's transitions suspect — about half of them
    /// ordinary interruption. A finished clause has to pass, however abruptly the speaker
    /// stopped.
    @Test("a finished clause is not flagged, with or without punctuation")
    func ignoresFinishedClauses() {
        #expect(!TranscriptAttribution.breaksOffMidSentence("달기는 했어요."))
        #expect(!TranscriptAttribution.breaksOffMidSentence("그렇게 하겠습니다"))
        #expect(!TranscriptAttribution.breaksOffMidSentence("네"))
        #expect(!TranscriptAttribution.breaksOffMidSentence(""))
    }

    /// A bare particle is a word in its own right here — the recogniser emits one when someone
    /// hesitates. It is listed as a dangling word, and must not also match as a suffix, or
    /// every single-letter word would fire.
    @Test("a one-letter word matches only as itself")
    func handlesSingleLetterWords() {
        #expect(TranscriptAttribution.breaksOffMidSentence("그"))
        #expect(!TranscriptAttribution.breaksOffMidSentence("나"))
    }

    /// What the report is for: a count of transitions that cut a sentence, with enough context
    /// to read each one back.
    @Test("the report counts suspect transitions and keeps their context")
    func reportsSuspects() {
        let report = TranscriptAttribution.report(
            segments: [
                segment("system-1", 0, 5, "네 그러면 제가"),
                segment("system-2", 5, 11, "계속 코드리뷰를 오전에 했습니다"),
                segment("system-1", 11, 16, "알겠습니다"),
            ],
            spans: [
                DiarizedSpan(speakerID: "system-1", range: TimeRange(start: 0, end: 5)),
                DiarizedSpan(speakerID: "system-2", range: TimeRange(start: 5, end: 6)),
            ])

        #expect(report.turns == 3)
        #expect(report.transitions == 2)
        #expect(report.suspects.count == 1)

        let suspect = report.suspects[0]
        #expect(suspect.at == 5)
        #expect(suspect.from == "system-1")
        #expect(suspect.to == "system-2")
        #expect(suspect.before.hasSuffix("제가"))
        #expect(suspect.after.hasPrefix("계속"))

        // Short spans are counted separately: they turned out to be correlated with bad
        // attribution but not to cause it, so the two numbers have to stay apart.
        #expect(report.spans == 2)
        #expect(report.shortSpans == 1)
    }

    /// The suspect has to point at the line that opens with the stolen words, not the one that
    /// trails off before them — that is the line someone reassigns. A timestamp cannot say
    /// which, because both turns touch the same instant.
    @Test("a suspect points at the segment that starts the next turn")
    func suspectPointsAtTheNextTurn() {
        let trailing = TranscriptSegment(
            track: .system, speakerID: "system-1",
            range: TimeRange(start: 0, end: 5), text: "네 그러면 제가", isFinal: true)
        let stolen = TranscriptSegment(
            track: .system, speakerID: "system-2",
            range: TimeRange(start: 5, end: 11), text: "계속 코드리뷰를 했습니다", isFinal: true)
        // A second segment in the same turn, to prove the suspect points at the turn's first
        // one rather than whichever happens to come last.
        let continued = TranscriptSegment(
            track: .system, speakerID: "system-2",
            range: TimeRange(start: 11, end: 14), text: "네 개였어요", isFinal: true)

        let report = TranscriptAttribution.report(segments: [trailing, stolen, continued])

        #expect(report.suspects.count == 1)
        #expect(report.suspects[0].segmentID == stolen.id)
        #expect(report.suspects[0].segmentID != trailing.id)
        #expect(report.suspects[0].segmentID != continued.id)
    }

    /// A transcript nobody spoke into, and one with a single speaker, both have no transitions
    /// to judge. Dividing by that would report a rate of nothing.
    @Test("a transcript with no speaker change reports no rate")
    func handlesDegenerateTranscripts() {
        let empty = TranscriptAttribution.report(segments: [])
        #expect(empty.turns == 0)
        #expect(empty.transitions == 0)
        #expect(empty.suspectRate == 0)

        let single = TranscriptAttribution.report(segments: [segment("system-1", 0, 9, "혼자")])
        #expect(single.turns == 1)
        #expect(single.transitions == 0)
        #expect(single.suspectRate == 0)
    }
}
