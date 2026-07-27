import Foundation
import Testing

@testable import VoiceLogCore

private func segment(_ text: String) -> TranscriptSegment {
    TranscriptSegment(
        track: .microphone, speakerID: "me", range: TimeRange(start: 0, end: 1), text: text,
        isFinal: true)
}

@Suite("TranscriptDiagnosis")
struct TranscriptDiagnosisTests {

    /// A transcript with words in it needs no explanation, and offering one would be alarming.
    @Test("a transcript that has content is not diagnosed at all")
    func successIsSilent() {
        let reason = TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: [segment("안녕하세요")], duration: 5, hadAudibleSound: true,
            engine: .whisperLargeV3)

        #expect(reason == nil)
    }

    /// The case that sent us here: a recording just under a second, run through the app's
    /// default engine, comes back empty. Saying nothing leaves it indistinguishable from a
    /// broken app.
    @Test("a recording too short for the engine is named as such")
    func tooShortForWhisper() {
        let reason = TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: [], duration: 0.88, hadAudibleSound: true, engine: .whisperLargeV3)

        #expect(reason == .tooShort(duration: 0.88, engine: .whisperLargeV3))
    }

    /// The same 0.88s of audio transcribes fine on Apple's recogniser, so blaming the length
    /// there would be wrong — the shortest workable clip differs by engine.
    @Test("what counts as too short depends on the engine")
    func thresholdIsPerEngine() {
        let whisper = TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: [], duration: 0.88, hadAudibleSound: true, engine: .whisperLargeV3)
        let apple = TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: [], duration: 0.88, hadAudibleSound: true, engine: .apple)

        #expect(whisper == .tooShort(duration: 0.88, engine: .whisperLargeV3))
        #expect(apple == .noSpeechRecognized)
    }

    /// Silence has its own answer. Telling someone their recording was too short when the
    /// microphone was muted sends them off fixing the wrong thing.
    @Test("silence is reported as silence, not as length")
    func silenceOutranksLength() {
        let reason = TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: [], duration: 0.5, hadAudibleSound: false, engine: .whisperLargeV3)

        #expect(reason == .noAudibleSound)
    }

    /// A long recording that comes back empty is a different problem — wrong language, or
    /// speech the model could not make out — and guessing between them would be dishonest.
    @Test("a long empty transcript is not explained away")
    func longRecordingGetsGenericReason() {
        let reason = TranscriptDiagnosis.reasonForEmptyTranscript(
            segments: [], duration: 600, hadAudibleSound: true, engine: .whisperLargeV3)

        #expect(reason == .noSpeechRecognized)
    }

    /// Every reason is shown to a user, so none may be blank, and the length case has to carry
    /// the figures that explain it — "too short" with no numbers is not actionable.
    @Test("each reason produces a message a user can act on")
    func messagesAreUsable() {
        #expect(!EmptyTranscriptReason.noAudibleSound.message.isEmpty)
        #expect(!EmptyTranscriptReason.noSpeechRecognized.message.isEmpty)

        let tooShort = EmptyTranscriptReason.tooShort(
            duration: 0.88, engine: .whisperLargeV3
        ).message
        #expect(tooShort.contains("0.9"))
        #expect(tooShort.contains(TranscriptionEngine.whisperLargeV3.displayName))
    }

    /// Losing speaker labels is survivable; losing them silently is not. The result looks
    /// exactly like a genuine one-person recording, so the reader has no way to tell that
    /// separation collapsed rather than that one person spoke.
    @Test("a diarization failure produces a message that says the transcript is still good")
    func speakerFailureIsExplained() {
        let note = SpeakerSeparationNote.failed("No speech detected in audio")

        #expect(note.message.contains("화자 분리에 실패"))
        // The distinction that matters: the words are fine, only the labels are not.
        #expect(note.message.contains("전사문"))
        // The underlying reason is carried through rather than flattened to "failed".
        #expect(note.message.contains("No speech detected in audio"))
    }

    /// Stored on the recording, so it has to survive the round trip the recording makes.
    @Test("the note survives storage")
    func speakerNoteRoundTrips() throws {
        let recording = Recording(
            title: "회의", localeIdentifier: "ko",
            speakerSeparationNote: .failed("No speech detected in audio"))

        let data = try JSONEncoder().encode(recording)
        let decoded = try JSONDecoder().decode(Recording.self, from: data)

        #expect(decoded.speakerSeparationNote == .failed("No speech detected in audio"))
    }

    /// Recordings written before this existed must still load, and must not claim a failure
    /// that was never recorded.
    @Test("a recording saved before the note existed decodes without one")
    func olderRecordingsDecode() throws {
        let json = #"{"id":"1F0A2B3C-0000-0000-0000-000000000001","title":"회의","#
            + #""createdAt":774835200,"duration":12.0,"localeIdentifier":"ko","#
            + #""speakers":[],"segments":[]}"#

        let decoded = try JSONDecoder().decode(Recording.self, from: Data(json.utf8))

        #expect(decoded.speakerSeparationNote == nil)
    }

    /// The figures exist to explain a failure, never to refuse audio, so they must stay at or
    /// below the shortest clip each engine was actually seen to handle. Measured with Korean
    /// speech: Apple produced text at 0.79s, Whisper at 1.44s, Parakeet rejects under 0.30s.
    @Test("the stated minimums match what each engine was measured to do")
    func minimumsReflectMeasurement() {
        #expect(TranscriptionEngine.apple.shortestReliableAudio <= 0.79)
        #expect(TranscriptionEngine.whisperLargeV3.shortestReliableAudio <= 1.44)
        #expect(TranscriptionEngine.parakeetV3.shortestReliableAudio >= 0.30)

        // Whisper needing more audio than Apple is the whole reason this exists.
        #expect(
            TranscriptionEngine.whisperLargeV3.shortestReliableAudio
                > TranscriptionEngine.apple.shortestReliableAudio)
    }
}
