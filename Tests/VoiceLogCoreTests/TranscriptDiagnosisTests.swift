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

    /// The collapse is only worth reporting if the message says what to do about it. Measured,
    /// naming the attendee count is the one lever that changes the result, so the message has
    /// to name it too.
    @Test("a collapse to one speaker points at the setting that fixes it")
    func collapseMessageNamesTheFix() {
        let message = SpeakerSeparationNote.collapsedToOneSpeaker.message

        #expect(message.contains("참석자 수"))
        #expect(message.contains("다시 처리"))
        // Phrased as a condition rather than a verdict: one speaker is also what a genuine
        // one-person recording looks like, and nothing here can tell the two apart.
        #expect(message.contains("실제로 여러 명"))
    }

    /// Everything on one speaker, with the clusterer left to decide, is the failure measured on
    /// a real 63.7-minute seven-speaker meeting: 458 spans, all merged onto one person.
    @Test("an unconstrained run that yields one speaker is reported")
    func collapseIsDetected() async {
        let processor = MeetingProcessor(engine: .apple)
        let spans = (0..<40).map { index in
            DiarizedSpan(
                speakerID: "system-1",
                range: TimeRange(start: Double(index) * 10, end: Double(index) * 10 + 9))
        }

        await processor.noteIfCollapsedToOneSpeaker(spans)

        #expect(await processor.speakerSeparationNote == .collapsedToOneSpeaker)
    }

    /// Asking for one speaker and getting one is not a failure, and reporting it would train
    /// the reader to ignore the banner.
    @Test("a run given a speaker count is never reported as collapsed")
    func constrainedRunIsSilent() async {
        let processor = MeetingProcessor(engine: .apple, expectedSpeakers: 1)
        let spans = (0..<40).map { index in
            DiarizedSpan(
                speakerID: "system-1",
                range: TimeRange(start: Double(index) * 10, end: Double(index) * 10 + 9))
        }

        await processor.noteIfCollapsedToOneSpeaker(spans)

        #expect(await processor.speakerSeparationNote == nil)
    }

    /// Two speakers is separation working. Nothing to say.
    @Test("a run that separates speakers is not reported")
    func separatedRunIsSilent() async {
        let processor = MeetingProcessor(engine: .apple)
        let spans = [
            DiarizedSpan(speakerID: "system-1", range: TimeRange(start: 0, end: 200)),
            DiarizedSpan(speakerID: "system-2", range: TimeRange(start: 200, end: 400)),
        ]

        await processor.noteIfCollapsedToOneSpeaker(spans)

        #expect(await processor.speakerSeparationNote == nil)
    }

    /// A short clip of one person talking is the ordinary case, not a collapse, and a banner on
    /// every voice memo would be noise.
    @Test("a short single-speaker recording is left alone")
    func shortRecordingIsSilent() async {
        let processor = MeetingProcessor(engine: .apple)
        let spans = [DiarizedSpan(speakerID: "system-1", range: TimeRange(start: 0, end: 30))]

        await processor.noteIfCollapsedToOneSpeaker(spans)

        #expect(await processor.speakerSeparationNote == nil)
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
