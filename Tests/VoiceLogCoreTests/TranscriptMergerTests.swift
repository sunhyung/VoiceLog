import Foundation
import Testing

@testable import VoiceLogCore

private func word(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> TimedWord {
    TimedWord(text: text, range: TimeRange(start: start, end: end))
}

private func span(_ id: String, _ start: TimeInterval, _ end: TimeInterval) -> DiarizedSpan {
    DiarizedSpan(speakerID: id, range: TimeRange(start: start, end: end))
}

@Suite("TranscriptMerger")
struct TranscriptMergerTests {

    @Test("no words produces no segments")
    func emptyWords() {
        let result = TranscriptMerger.merge(
            words: [], with: [span("s1", 0, 10)], track: .system, fallbackSpeakerID: "unknown")
        #expect(result.isEmpty)
    }

    @Test("with no diarization spans every word falls back to one speaker")
    func noSpansUsesFallback() {
        let result = TranscriptMerger.merge(
            words: [word("안녕", 0, 1), word(" 하세요", 1, 2)],
            with: [],
            track: .system,
            fallbackSpeakerID: "unknown")

        #expect(result.count == 1)
        #expect(result[0].speakerID == "unknown")
        #expect(result[0].text == "안녕 하세요")
        #expect(result[0].range == TimeRange(start: 0, end: 2))
    }

    @Test("alternating speakers split into separate segments in time order")
    func alternatingSpeakers() {
        let words = [
            word("먼저", 0.0, 1.0),
            word(" 말합니다", 1.0, 2.0),
            word("이제", 3.0, 4.0),
            word(" 제가", 4.0, 5.0),
        ]
        let spans = [span("s1", 0.0, 2.5), span("s2", 2.5, 5.0)]

        let result = TranscriptMerger.merge(
            words: words, with: spans, track: .system, fallbackSpeakerID: "unknown")

        #expect(result.count == 2)
        #expect(result[0].speakerID == "s1")
        #expect(result[0].text == "먼저 말합니다")
        #expect(result[0].range == TimeRange(start: 0.0, end: 2.0))
        #expect(result[1].speakerID == "s2")
        #expect(result[1].text == "이제 제가")
        #expect(result[1].range == TimeRange(start: 3.0, end: 5.0))
    }

    @Test("a word straddling two spans goes to the one it overlaps most")
    func straddlingWordPicksMajorityOverlap() {
        // Word 1.0–2.0: 0.3s inside s1, 0.7s inside s2 -> s2 wins.
        let spans = [span("s1", 0.0, 1.3), span("s2", 1.3, 4.0)]
        let result = TranscriptMerger.merge(
            words: [word("경계", 1.0, 2.0)], with: spans, track: .system,
            fallbackSpeakerID: "unknown")

        #expect(result.count == 1)
        #expect(result[0].speakerID == "s2")
    }

    @Test("a word in silence attaches to the nearest span rather than the fallback")
    func wordOutsideAllSpansSnapsToNearest() {
        let spans = [span("s1", 0.0, 1.0), span("s2", 10.0, 12.0)]
        let result = TranscriptMerger.merge(
            words: [word("사이", 8.0, 8.5)], with: spans, track: .system,
            fallbackSpeakerID: "unknown")

        #expect(result.count == 1)
        #expect(result[0].speakerID == "s2")
    }

    @Test("a long pause breaks one speaker's words into separate segments")
    func longPauseSplitsSameSpeaker() {
        let words = [word("처음", 0.0, 1.0), word("나중", 20.0, 21.0)]
        let spans = [span("s1", 0.0, 25.0)]

        let result = TranscriptMerger.merge(
            words: words, with: spans, track: .system, fallbackSpeakerID: "unknown",
            maxGap: 1.5)

        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.speakerID == "s1" })
        #expect(result[0].text == "처음")
        #expect(result[1].text == "나중")
    }

    @Test("a pause shorter than maxGap keeps words in one segment")
    func shortPauseKeepsOneSegment() {
        let words = [word("처음", 0.0, 1.0), word(" 나중", 2.0, 3.0)]
        let result = TranscriptMerger.merge(
            words: words, with: [span("s1", 0.0, 5.0)], track: .system,
            fallbackSpeakerID: "unknown", maxGap: 1.5)

        #expect(result.count == 1)
        #expect(result[0].text == "처음 나중")
    }

    @Test("merged segments carry the track they came from and are marked final")
    func segmentsCarryTrackAndFinality() {
        let result = TranscriptMerger.merge(
            words: [word("테스트", 0, 1)], with: [span("s1", 0, 1)], track: .microphone,
            fallbackSpeakerID: "me")

        #expect(result[0].track == .microphone)
        #expect(result[0].isFinal)
    }

    @Test("unsorted input words are handled in chronological order")
    func unsortedWordsAreSorted() {
        let words = [word(" 둘째", 1.0, 2.0), word("첫째", 0.0, 1.0)]
        let result = TranscriptMerger.merge(
            words: words, with: [span("s1", 0.0, 3.0)], track: .system,
            fallbackSpeakerID: "unknown")

        #expect(result.count == 1)
        #expect(result[0].text == "첫째 둘째")
    }

    @Test("blank words are dropped so they cannot create empty segments")
    func blankWordsDropped() {
        let words = [word("  ", 0.0, 0.2), word("내용", 0.2, 1.0)]
        let result = TranscriptMerger.merge(
            words: words, with: [span("s1", 0.0, 2.0)], track: .system,
            fallbackSpeakerID: "unknown")

        #expect(result.count == 1)
        #expect(result[0].text == "내용")
    }
}

@Suite("TimeRange")
struct TimeRangeTests {

    @Test("overlap of disjoint ranges is zero")
    func disjointOverlap() {
        #expect(TimeRange(start: 0, end: 1).overlap(with: TimeRange(start: 2, end: 3)) == 0)
    }

    @Test("overlap is the shared duration")
    func partialOverlap() {
        #expect(TimeRange(start: 0, end: 2).overlap(with: TimeRange(start: 1, end: 5)) == 1)
    }

    @Test("an end before the start is clamped so duration is never negative")
    func invertedRangeIsClamped() {
        #expect(TimeRange(start: 5, end: 1).duration == 0)
    }
}
