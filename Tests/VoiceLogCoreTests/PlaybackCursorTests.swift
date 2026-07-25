import Foundation
import Testing

@testable import VoiceLogCore

private func segment(
    _ track: AudioTrack,
    _ start: TimeInterval,
    _ end: TimeInterval,
    _ text: String = "말"
) -> TranscriptSegment {
    TranscriptSegment(
        track: track, speakerID: "me", range: TimeRange(start: start, end: end), text: text,
        isFinal: true)
}

@Suite("PlaybackCursor.activeSegment")
struct PlaybackCursorActiveTests {
    @Test("the segment under the playhead is the one highlighted")
    func picksContainingSegment() {
        let a = segment(.system, 0, 2)
        let b = segment(.system, 2, 5)
        let c = segment(.system, 5, 9)

        #expect(PlaybackCursor.activeSegment(in: [a, b, c], track: .system, at: 3.0)?.id == b.id)
        #expect(PlaybackCursor.activeSegment(in: [a, b, c], track: .system, at: 0.0)?.id == a.id)
        #expect(PlaybackCursor.activeSegment(in: [a, b, c], track: .system, at: 8.9)?.id == c.id)
    }

    /// Highlighting a segment from the other track would point the user at a line that is not
    /// the audio they are hearing — the two tracks are separate files with separate playheads.
    @Test("only the playing track is considered")
    func ignoresOtherTrack() {
        let mic = segment(.microphone, 0, 10, "내 말")
        let system = segment(.system, 0, 10, "상대 말")

        #expect(
            PlaybackCursor.activeSegment(in: [mic, system], track: .system, at: 5.0)?.id
                == system.id)
        #expect(
            PlaybackCursor.activeSegment(in: [mic, system], track: .microphone, at: 5.0)?.id
                == mic.id)
    }

    /// Silence between two people talking is common. Holding the previous highlight there would
    /// claim words are being spoken when none are.
    @Test("a gap between segments highlights nothing")
    func gapHighlightsNothing() {
        let a = segment(.system, 0, 2)
        let b = segment(.system, 6, 8)

        #expect(PlaybackCursor.activeSegment(in: [a, b], track: .system, at: 4.0) == nil)
    }

    @Test("a playhead before the first or past the last segment highlights nothing")
    func outsideHighlightsNothing() {
        let a = segment(.system, 3, 5)

        #expect(PlaybackCursor.activeSegment(in: [a], track: .system, at: 1.0) == nil)
        #expect(PlaybackCursor.activeSegment(in: [a], track: .system, at: 5.0) == nil)
        #expect(PlaybackCursor.activeSegment(in: [], track: .system, at: 1.0) == nil)
    }

    /// The diarizer can hand back spans that touch or overlap by a few milliseconds. Two lines
    /// lit at once reads as a bug, so exactly one has to win, and it is the one that started
    /// most recently — that is the voice currently being heard.
    @Test("when segments overlap the later-starting one wins")
    func overlapPicksLatestStart() {
        let a = segment(.system, 0, 4, "먼저")
        let b = segment(.system, 3, 7, "나중")

        #expect(PlaybackCursor.activeSegment(in: [a, b], track: .system, at: 3.5)?.id == b.id)
    }

    /// Segments arrive ordered, but a transcript that has been edited or merged need not stay
    /// that way, and an unsorted list must not silently highlight the wrong line.
    @Test("an out-of-order list is still resolved correctly")
    func unsortedInput() {
        let late = segment(.system, 5, 9, "뒤")
        let early = segment(.system, 0, 2, "앞")

        #expect(
            PlaybackCursor.activeSegment(in: [late, early], track: .system, at: 1.0)?.id
                == early.id)
    }
}

@Suite("PlaybackCursor navigation")
struct PlaybackCursorNavigationTests {
    private let segments = [
        segment(.system, 0, 2, "하나"),
        segment(.microphone, 2, 4, "둘"),
        segment(.system, 4, 6, "셋"),
    ]

    /// Skipping is a listening control, not a reading one: the user wants the next thing said
    /// on the track they are hearing, so the other track's lines are not stops along the way.
    @Test("skipping forward lands on the next segment of the same track")
    func nextOnSameTrack() {
        let next = PlaybackCursor.segment(after: 0.5, in: segments, track: .system)
        #expect(next?.range.start == 4)
    }

    /// Just after a line begins, "previous" means the line before it — the same as every music
    /// player, where an immediate press goes back a track rather than restarting the current one.
    @Test("skipping back near the start of a segment lands on the previous one")
    func previousOnSameTrack() {
        let previous = PlaybackCursor.segment(before: 4.3, in: segments, track: .system)
        #expect(previous?.range.start == 0)
    }

    /// Once well into a line, "previous" restarts it: that is what a listener who missed the
    /// last sentence is asking for, and jumping back a whole segment would overshoot it.
    @Test("skipping back from well inside a segment restarts that segment")
    func previousRestartsCurrent() {
        let previous = PlaybackCursor.segment(before: 5.8, in: segments, track: .system)
        #expect(previous?.range.start == 4)
    }

    /// Nothing to skip to must be reported as such, so the caller can disable the control
    /// rather than move the playhead to a place with no words.
    @Test("there is nothing beyond the ends")
    func endsReportNothing() {
        #expect(PlaybackCursor.segment(after: 5.0, in: segments, track: .system) == nil)
        #expect(PlaybackCursor.segment(before: 0.4, in: segments, track: .system) == nil)
    }
}
