import Foundation
import Testing

@testable import VoiceLogCore

private func searchFixture(
    title: String = "주간 회의",
    importedFilename: String? = nil,
    speakerName: String = "참석자 1",
    texts: [String] = ["안녕하세요", "배포 일정을 확인했습니다"]
) -> Recording {
    Recording(
        title: title,
        localeIdentifier: "ko-KR",
        importedFilename: importedFilename,
        speakers: [
            Speaker(id: "system-1", displayName: speakerName, track: .system, colorIndex: 0)
        ],
        segments: texts.enumerated().map { index, text in
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: Double(index) * 5, end: Double(index) * 5 + 4),
                text: text, isFinal: true)
        })
}

@Suite("RecordingSearch")
struct RecordingSearchTests {

    @Test("an empty query keeps the whole library rather than emptying it")
    func emptyQueryMatchesEverything() {
        let library = [searchFixture(), searchFixture(title: "다른 회의")]

        #expect(RecordingSearch.filter(library, query: "").count == 2)
        #expect(RecordingSearch.filter(library, query: "   ").count == 2)
    }

    @Test("a transcript word finds the recording even when the title does not contain it")
    func matchesTranscriptText() {
        let recording = searchFixture(title: "무제")

        #expect(RecordingSearch.matches(recording, query: "배포"))
        #expect(!RecordingSearch.matches(recording, query: "존재하지않는단어"))
    }

    @Test("titles and speaker names are searchable too")
    func matchesTitleAndSpeaker() {
        let recording = searchFixture(title: "주간 회의", speakerName: "김철수")

        #expect(RecordingSearch.matches(recording, query: "주간"))
        #expect(RecordingSearch.matches(recording, query: "김철수"))
    }

    @Test("the original filename of an imported recording is searchable")
    func matchesImportedFilename() {
        let recording = searchFixture(title: "무제", importedFilename: "interview-final.m4a")

        #expect(RecordingSearch.matches(recording, query: "interview"))
    }

    @Test("search ignores case and accents")
    func caseAndDiacriticInsensitive() {
        let recording = searchFixture(texts: ["Deployment scheduled for café"])

        #expect(RecordingSearch.matches(recording, query: "DEPLOYMENT"))
        #expect(RecordingSearch.matches(recording, query: "cafe"))
    }

    @Test("surrounding whitespace in the query is ignored")
    func queryIsTrimmed() {
        #expect(RecordingSearch.matches(searchFixture(), query: "  배포  "))
    }

    @Test("filtering preserves the order it was given")
    func filterPreservesOrder() {
        let library = [
            searchFixture(title: "첫째", texts: ["공통어"]),
            searchFixture(title: "둘째", texts: ["관계없음"]),
            searchFixture(title: "셋째", texts: ["공통어"]),
        ]

        #expect(RecordingSearch.filter(library, query: "공통어").map(\.title) == ["첫째", "셋째"])
    }

    @Test("only segments whose text matches are highlighted")
    func matchingSegmentsAreTextOnly() {
        let recording = searchFixture(speakerName: "김철수", texts: ["배포 이야기", "다른 이야기"])

        let hits = RecordingSearch.matchingSegmentIDs(in: recording, query: "배포")
        #expect(hits.count == 1)
        #expect(hits.contains(recording.segments[0].id))

        // A speaker-name match must not light up every line that person spoke.
        #expect(RecordingSearch.matchingSegmentIDs(in: recording, query: "김철수").isEmpty)
    }

    @Test("an empty query highlights nothing")
    func emptyQueryHighlightsNothing() {
        #expect(RecordingSearch.matchingSegmentIDs(in: searchFixture(), query: "").isEmpty)
    }
}

@Suite("Recording.updatingSegment")
struct SegmentEditTests {

    @Test("editing replaces only that segment's text")
    func editsOneSegment() {
        let original = searchFixture(texts: ["틀린 문장", "맞는 문장"])
        let updated = original.updatingSegment(withID: original.segments[0].id, text: "고친 문장")

        #expect(updated.segments[0].text == "고친 문장")
        #expect(updated.segments[1].text == "맞는 문장")
    }

    @Test("timing and speaker survive an edit")
    func timingAndSpeakerPreserved() {
        let original = searchFixture()
        let target = original.segments[0]
        let updated = original.updatingSegment(withID: target.id, text: "새 내용")

        #expect(updated.segments[0].range == target.range)
        #expect(updated.segments[0].speakerID == target.speakerID)
        #expect(updated.segments[0].track == target.track)
        #expect(updated.segments[0].id == target.id)
    }

    @Test("surrounding whitespace is trimmed")
    func trimsWhitespace() {
        let original = searchFixture()
        let updated = original.updatingSegment(withID: original.segments[0].id, text: "  정리됨 ")

        #expect(updated.segments[0].text == "정리됨")
    }

    @Test("a blank edit is ignored, since deleting is a different decision")
    func blankEditIgnored() {
        let original = searchFixture()

        #expect(original.updatingSegment(withID: original.segments[0].id, text: "") == original)
        #expect(original.updatingSegment(withID: original.segments[0].id, text: "  ") == original)
    }

    @Test("editing an unknown segment changes nothing")
    func unknownSegmentIsNoOp() {
        let original = searchFixture()

        #expect(original.updatingSegment(withID: UUID(), text: "새 내용") == original)
    }
}
