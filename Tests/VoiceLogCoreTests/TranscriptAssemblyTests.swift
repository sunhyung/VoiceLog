import Foundation
import Testing

@testable import VoiceLogCore

private func segment(
    _ track: AudioTrack, _ speaker: String, _ start: TimeInterval, _ end: TimeInterval,
    _ text: String
) -> TranscriptSegment {
    TranscriptSegment(
        track: track, speakerID: speaker, range: TimeRange(start: start, end: end), text: text,
        isFinal: true)
}

@Suite("TranscriptAssembly")
struct TranscriptAssemblyTests {

    @Test("segments from both tracks interleave chronologically")
    func interleavesByTime() {
        let mic = [
            segment(.microphone, "me", 0.0, 2.0, "안녕하세요"),
            segment(.microphone, "me", 6.0, 7.0, "네 맞습니다"),
        ]
        let system = [
            segment(.system, "system-1", 2.5, 5.0, "반갑습니다")
        ]

        let result = TranscriptAssembly.combine([mic, system], localUserName: "나")

        #expect(result.segments.map(\.text) == ["안녕하세요", "반갑습니다", "네 맞습니다"])
    }

    @Test("the local user is named and always listed first")
    func localUserNamedFirst() {
        let system = [segment(.system, "system-1", 0.0, 1.0, "먼저")]
        let mic = [segment(.microphone, "me", 5.0, 6.0, "나중")]

        let result = TranscriptAssembly.combine([system, mic], localUserName: "나")

        #expect(result.speakers.first?.id == Speaker.localUserID)
        #expect(result.speakers.first?.displayName == "나")
        #expect(result.speakers.first?.track == .microphone)
    }

    @Test("remote speakers are numbered by first appearance")
    func remoteSpeakersNumberedByAppearance() {
        let system = [
            segment(.system, "system-2", 0.0, 1.0, "먼저 말한 사람"),
            segment(.system, "system-1", 2.0, 3.0, "나중 말한 사람"),
        ]

        let result = TranscriptAssembly.combine([system], localUserName: "나")

        // Numbering follows who is heard first, not the raw diarizer label.
        #expect(result.speakers.map(\.id) == ["system-2", "system-1"])
        #expect(result.speakers.map(\.displayName) == ["참석자 1", "참석자 2"])
    }

    @Test("every speaker gets a distinct colour index")
    func distinctColorIndices() {
        let mic = [segment(.microphone, "me", 0.0, 1.0, "가")]
        let system = [
            segment(.system, "system-1", 1.0, 2.0, "나"),
            segment(.system, "system-2", 2.0, 3.0, "다"),
        ]

        let result = TranscriptAssembly.combine([mic, system], localUserName: "나")
        let indices = result.speakers.map(\.colorIndex)

        #expect(indices.count == 3)
        #expect(Set(indices).count == 3)
    }

    @Test("no segments yields no speakers")
    func emptyInput() {
        let result = TranscriptAssembly.combine([], localUserName: "나")
        #expect(result.segments.isEmpty)
        #expect(result.speakers.isEmpty)
    }

    @Test("a track with no speech does not invent a speaker")
    func emptyTrackAddsNothing() {
        let result = TranscriptAssembly.combine(
            [[], [segment(.system, "system-1", 0.0, 1.0, "혼자")]], localUserName: "나")

        #expect(result.speakers.map(\.id) == ["system-1"])
    }

    @Test("simultaneous segments are ordered with the microphone first for stable output")
    func tieBreakIsDeterministic() {
        let mic = [segment(.microphone, "me", 1.0, 2.0, "동시에 나")]
        let system = [segment(.system, "system-1", 1.0, 2.0, "동시에 상대")]

        let a = TranscriptAssembly.combine([mic, system], localUserName: "나")
        let b = TranscriptAssembly.combine([system, mic], localUserName: "나")

        #expect(a.segments.map(\.text) == b.segments.map(\.text))
        #expect(a.segments.first?.track == .microphone)
    }
}
