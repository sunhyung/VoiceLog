import Foundation
import Testing

@testable import VoiceLogCore

private func recording(
    speakers: [(String, String)],
    segments: [(String, String)]
) -> Recording {
    Recording(
        title: "회의",
        localeIdentifier: "ko",
        speakers: speakers.enumerated().map { index, s in
            Speaker(id: s.0, displayName: s.1, track: .microphone, colorIndex: index)
        },
        segments: segments.enumerated().map { index, s in
            TranscriptSegment(
                track: .microphone, speakerID: s.0,
                range: TimeRange(start: Double(index), end: Double(index) + 1),
                text: s.1, isFinal: true)
        })
}

@Suite("Recording.mergingSpeaker")
struct SpeakerMergeTests {

    /// The failure this exists for: forcing a speaker count split one person into two, and the
    /// diarizer offers no way back. Everything the phantom speaker said belongs to the real one.
    @Test("every segment moves to the speaker kept")
    func movesSegments() {
        let input = recording(
            speakers: [("room-1", "진행자"), ("room-2", "참석자 2")],
            segments: [("room-1", "시작하겠습니다"), ("room-2", "어떠셨나요"), ("room-1", "알겠습니다")])

        let merged = input.mergingSpeaker(withID: "room-2", into: "room-1")

        #expect(merged.segments.allSatisfy { $0.speakerID == "room-1" })
        #expect(merged.speakers.map(\.id) == ["room-1"])
    }

    /// The kept speaker is the one the user has been naming and colouring; a merge must not
    /// quietly adopt the discarded one's identity.
    @Test("the kept speaker's name and colour survive")
    func keepsIdentityOfTarget() {
        let input = recording(
            speakers: [("room-1", "진행자"), ("room-2", "참석자 2")],
            segments: [("room-2", "안녕하세요")])

        let merged = input.mergingSpeaker(withID: "room-2", into: "room-1")

        #expect(merged.speaker(withID: "room-1")?.displayName == "진행자")
        #expect(merged.speaker(withID: "room-1")?.colorIndex == 0)
    }

    /// Timings and text are not what a merge is about, and moving a segment between speakers
    /// must not disturb where it sits in the recording.
    @Test("text and timing are untouched")
    func preservesSegmentContent() {
        let input = recording(
            speakers: [("room-1", "진행자"), ("room-2", "참석자 2")],
            segments: [("room-2", "안녕하세요")])

        let merged = input.mergingSpeaker(withID: "room-2", into: "room-1")

        #expect(merged.segments[0].text == "안녕하세요")
        #expect(merged.segments[0].range == input.segments[0].range)
        #expect(merged.segments[0].id == input.segments[0].id)
    }

    /// Merging a speaker into itself would delete them and leave their segments pointing at
    /// nobody, so it is refused rather than half-applied.
    @Test("a speaker cannot be merged into itself")
    func refusesSelfMerge() {
        let input = recording(
            speakers: [("room-1", "진행자")], segments: [("room-1", "안녕하세요")])

        #expect(input.mergingSpeaker(withID: "room-1", into: "room-1") == input)
    }

    /// A stale identifier — from a list refreshed under the user's fingers — must change
    /// nothing rather than drop segments on the floor.
    @Test("an unknown speaker changes nothing")
    func unknownSpeakerIsANoOp() {
        let input = recording(
            speakers: [("room-1", "진행자")], segments: [("room-1", "안녕하세요")])

        #expect(input.mergingSpeaker(withID: "room-9", into: "room-1") == input)
        #expect(input.mergingSpeaker(withID: "room-1", into: "room-9") == input)
    }

    /// Merging repeatedly is how a badly over-split recording gets cleaned up, so the result
    /// has to stay usable as the input to the next merge.
    @Test("merges compose")
    func mergesCompose() {
        let input = recording(
            speakers: [("room-1", "진행자"), ("room-2", "둘"), ("room-3", "셋")],
            segments: [("room-1", "가"), ("room-2", "나"), ("room-3", "다")])

        let merged = input
            .mergingSpeaker(withID: "room-2", into: "room-1")
            .mergingSpeaker(withID: "room-3", into: "room-1")

        #expect(merged.speakers.map(\.id) == ["room-1"])
        #expect(merged.segments.map(\.text) == ["가", "나", "다"])
    }
}
