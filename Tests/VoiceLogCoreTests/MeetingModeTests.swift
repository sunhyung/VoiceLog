import Foundation
import Testing

@testable import VoiceLogCore

@Suite("MeetingMode")
struct MeetingModeTests {

    @Test("every mode records the microphone")
    func microphoneAlwaysOn() {
        for mode in MeetingMode.allCases {
            #expect(mode.capturesMicrophone)
        }
    }

    @Test("only a remote call captures system audio")
    func systemAudioOnlyForRemote() {
        #expect(MeetingMode.remote.capturesSystemAudio)
        // Capturing it in a room would only produce a silent track: nothing is playing.
        #expect(!MeetingMode.inPerson.capturesSystemAudio)
        #expect(!MeetingMode.soloNote.capturesSystemAudio)
    }

    @Test("only an in-person meeting diarizes the microphone")
    func micDiarizationOnlyForInPerson() {
        #expect(MeetingMode.inPerson.diarizesMicrophoneTrack)
        // Running a diarizer on a single-speaker track invites splitting one person in two.
        #expect(!MeetingMode.remote.diarizesMicrophoneTrack)
        #expect(!MeetingMode.soloNote.diarizesMicrophoneTrack)
    }

    @Test("only an in-person meeting needs the user to say who they are")
    func localUserNeedsNamingInPerson() {
        #expect(!MeetingMode.inPerson.identifiesLocalUserAutomatically)
        #expect(MeetingMode.remote.identifiesLocalUserAutomatically)
        #expect(MeetingMode.soloNote.identifiesLocalUserAutomatically)
    }

    @Test("no mode records nothing at all")
    func noSilentMode() {
        for mode in MeetingMode.allCases {
            #expect(mode.capturesMicrophone || mode.capturesSystemAudio)
        }
    }

    @Test("raw values are stable, because the mode is persisted in defaults")
    func rawValuesAreStable() {
        #expect(MeetingMode.remote.rawValue == "remote")
        #expect(MeetingMode.inPerson.rawValue == "inPerson")
        #expect(MeetingMode.soloNote.rawValue == "soloNote")
        #expect(MeetingMode(rawValue: "nonsense") == nil)
    }

    @Test("every mode is described for the picker")
    func modesAreDescribed() {
        for mode in MeetingMode.allCases {
            #expect(!mode.displayName.isEmpty)
            #expect(!mode.summary.isEmpty)
        }
    }
}

@Suite("Recording.renamingSpeaker")
struct SpeakerRenameTests {

    private func recording() -> Recording {
        Recording(
            title: "대면 회의",
            localeIdentifier: "ko-KR",
            speakers: [
                Speaker(id: "room-1", displayName: "참석자 1", track: .microphone, colorIndex: 0),
                Speaker(id: "room-2", displayName: "참석자 2", track: .microphone, colorIndex: 1),
            ],
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: "room-1",
                    range: TimeRange(start: 0, end: 2), text: "제가 시작하겠습니다", isFinal: true)
            ])
    }

    @Test("renaming changes only the named speaker")
    func renamesOneSpeaker() {
        let updated = recording().renamingSpeaker(withID: "room-1", to: "나")

        #expect(updated.speaker(withID: "room-1")?.displayName == "나")
        #expect(updated.speaker(withID: "room-2")?.displayName == "참석자 2")
    }

    @Test("segments keep pointing at the speaker by id, so none are rewritten")
    func segmentsAreUntouched() {
        let original = recording()
        let updated = original.renamingSpeaker(withID: "room-1", to: "김철수")

        #expect(updated.segments == original.segments)
        #expect(updated.displayName(forSpeakerID: "room-1") == "김철수")
    }

    @Test("surrounding whitespace is trimmed")
    func trimsWhitespace() {
        let updated = recording().renamingSpeaker(withID: "room-1", to: "  나  ")
        #expect(updated.speaker(withID: "room-1")?.displayName == "나")
    }

    @Test("a blank name is ignored rather than persisted")
    func blankNameIgnored() {
        let original = recording()
        #expect(original.renamingSpeaker(withID: "room-1", to: "   ") == original)
        #expect(original.renamingSpeaker(withID: "room-1", to: "") == original)
    }

    @Test("renaming an unknown speaker changes nothing")
    func unknownSpeakerIsNoOp() {
        let original = recording()
        #expect(original.renamingSpeaker(withID: "nobody", to: "나") == original)
    }

    @Test("two speakers may end up sharing a name without merging")
    func duplicateNamesStaySeparate() {
        let updated = recording()
            .renamingSpeaker(withID: "room-1", to: "나")
            .renamingSpeaker(withID: "room-2", to: "나")

        #expect(updated.speakers.count == 2)
        #expect(updated.speakers.map(\.id) == ["room-1", "room-2"])
    }
}
