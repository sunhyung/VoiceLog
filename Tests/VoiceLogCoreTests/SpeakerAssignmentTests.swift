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

@Suite("TranscriptGrouping.showsSpeaker")
struct TranscriptGroupingTests {

    /// A name repeated down every line of a long turn is noise: the eye needs it where the
    /// speaker changes and nowhere else.
    @Test("only the first segment of a run shows its speaker")
    func collapsesRuns() {
        let segments = recording(
            speakers: [("a", "가"), ("b", "나")],
            segments: [("a", "1"), ("a", "2"), ("b", "3"), ("a", "4")]
        ).segments

        #expect(TranscriptGrouping.showsSpeaker(at: 0, in: segments))
        #expect(!TranscriptGrouping.showsSpeaker(at: 1, in: segments))
        #expect(TranscriptGrouping.showsSpeaker(at: 2, in: segments))
        #expect(TranscriptGrouping.showsSpeaker(at: 3, in: segments))
    }

    /// The transcript has to open by saying who is talking, whatever follows.
    @Test("the first segment always shows its speaker")
    func firstAlwaysShows() {
        let segments = recording(
            speakers: [("a", "가")], segments: [("a", "1"), ("a", "2")]
        ).segments

        #expect(TranscriptGrouping.showsSpeaker(at: 0, in: segments))
    }

    /// Asked about a segment that is not there — a list refreshed mid-render — it must answer
    /// rather than trap.
    @Test("an index outside the transcript is handled")
    func outOfRangeIsSafe() {
        let segments = recording(speakers: [("a", "가")], segments: [("a", "1")]).segments

        #expect(!TranscriptGrouping.showsSpeaker(at: 5, in: segments))
        #expect(!TranscriptGrouping.showsSpeaker(at: -1, in: segments))
    }
}

@Suite("Recording speaker assignment")
struct SpeakerAssignmentTests {

    /// Diarization attributing a stretch to one person when several spoke is not something the
    /// clusterer can be argued out of, so the line is reassigned by hand instead.
    @Test("a segment can be moved to another speaker")
    func assignsToExistingSpeaker() {
        let input = recording(
            speakers: [("room-1", "진행자"), ("room-2", "에이든")],
            segments: [("room-1", "가"), ("room-1", "나")])

        let updated = input.assigningSpeaker(
            withID: "room-2", toSegmentWithID: input.segments[1].id)

        #expect(updated.segments.map(\.speakerID) == ["room-1", "room-2"])
        #expect(updated.segments[1].text == "나")
        #expect(updated.segments[1].range == input.segments[1].range)
    }

    /// The person the diarizer never noticed has no entry to be assigned to, so one is made in
    /// the same action — otherwise correcting them would take two steps and a detour.
    @Test("a segment can be moved to a speaker that does not exist yet")
    func assignsToNewSpeaker() {
        let input = recording(
            speakers: [("room-1", "진행자")], segments: [("room-1", "가"), ("room-1", "나")])

        let updated = input.assigningNewSpeaker(named: "에릭", toSegmentWithID: input.segments[1].id)

        #expect(updated.speakers.count == 2)
        let added = updated.speakers.first { $0.displayName == "에릭" }
        #expect(added != nil)
        #expect(updated.segments[1].speakerID == added?.id)
        // A distinct colour, or the legend would show two speakers as one.
        #expect(added?.colorIndex != updated.speaker(withID: "room-1")?.colorIndex)
        // The track follows the audio the segment came from, not a guess.
        #expect(added?.track == input.segments[1].track)
    }

    /// A speaker with nothing left to say is no longer a speaker in this meeting, and leaving
    /// them in the legend would claim someone was present who now says nothing.
    @Test("a speaker left with no segments is dropped")
    func prunesEmptySpeakers() {
        let input = recording(
            speakers: [("room-1", "진행자"), ("room-2", "에이든")],
            segments: [("room-1", "가"), ("room-2", "나")])

        let updated = input.assigningSpeaker(
            withID: "room-1", toSegmentWithID: input.segments[1].id)

        #expect(updated.speakers.map(\.id) == ["room-1"])
    }

    @Test("an unknown speaker or segment changes nothing")
    func unknownIsANoOp() {
        let input = recording(
            speakers: [("room-1", "진행자")], segments: [("room-1", "가")])

        #expect(
            input.assigningSpeaker(withID: "room-9", toSegmentWithID: input.segments[0].id)
                == input)
        #expect(input.assigningSpeaker(withID: "room-1", toSegmentWithID: UUID()) == input)
    }

    /// A blank name would produce a speaker nobody can tell apart from another blank one.
    @Test("a new speaker needs a name")
    func newSpeakerNeedsAName() {
        let input = recording(speakers: [("room-1", "진행자")], segments: [("room-1", "가")])

        #expect(
            input.assigningNewSpeaker(named: "   ", toSegmentWithID: input.segments[0].id)
                == input)
    }
}
