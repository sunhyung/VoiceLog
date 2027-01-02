import Foundation

/// Why a recording produced no transcript.
public enum EmptyTranscriptReason: Sendable, Hashable, Codable {
    /// The track carried no sound a recogniser could work with.
    case noAudibleSound
    /// There was sound, but less audio than this engine needs to return anything.
    case tooShort(duration: TimeInterval, engine: TranscriptionEngine)
    /// Audio of a workable length that the recogniser still made nothing of.
    case noSpeechRecognized

    public var message: String {
        switch self {
        case .noAudibleSound:
            return L10n.tr("diagnosis.empty.noAudibleSound")
        case .tooShort(let duration, let engine):
            let seconds = String(format: "%.1f", duration)
            let minimum = String(format: "%.1f", engine.shortestReliableAudio)
            return L10n.tr(
                "diagnosis.empty.tooShort",
                seconds, engine.displayName, minimum, TranscriptionEngine.apple.displayName)
        case .noSpeechRecognized:
            return L10n.tr("diagnosis.empty.noSpeechRecognized")
        }
    }
}

/// Why the speakers in a transcript may not be the speakers in the room.
///
/// Diarization is allowed to fail without taking the transcript down with it — losing speaker
/// labels is a far smaller loss than losing the words. Failing *quietly* is a different matter:
/// everything comes back attributed to one person, which is also exactly what a genuine
/// one-person recording looks like. Nothing told the two apart, so a meeting whose speaker
/// separation had collapsed was indistinguishable from one that simply had one speaker.
public enum SpeakerSeparationNote: Sendable, Hashable, Codable {
    /// The diarizer errored. Every word fell back to a single speaker.
    case failed(String)

    /// The diarizer ran, was left to work out the speaker count for itself, and put every span
    /// on one person.
    ///
    /// Distinct from ``failed`` because nothing went wrong that the pipeline can see: it
    /// segmented the audio into hundreds of spans and then clustered them all together, which
    /// is an ordinary result for a recording of one person and a total loss for a meeting. On a
    /// measured 63.7-minute seven-speaker meeting this is exactly what happened, and naming the
    /// number of attendees was the only lever that changed it.
    ///
    /// The message is a question rather than a verdict, and deliberately so. Nothing available
    /// after the run separates a collapse from a genuine monologue — the audio, the spans and
    /// the transcript look the same either way — so only the person who was there can say.
    case collapsedToOneSpeaker

    public var message: String {
        switch self {
        case .failed(let reason):
            return L10n.tr("diagnosis.speaker.failed", reason)
        case .collapsedToOneSpeaker:
            return L10n.tr("diagnosis.speaker.collapsed")
        }
    }
}

/// Explains an empty transcript.
///
/// A recording that comes back with no words is saved and listed like any other, and said
/// nothing about why. Silence, a clip below the engine's floor, and speech the model could not
/// make out are three different problems with three different fixes — and all three look
/// identical to the person staring at an empty transcript.
///
/// This only ever explains after the fact. Nothing here refuses audio: the figures below are
/// the shortest clips each engine was *observed* to handle, not boundaries anyone documented,
/// and discarding a recording on an estimate would be a far worse error than transcribing one
/// that turns out to hold nothing.
public enum TranscriptDiagnosis {

    /// The reason `segments` is empty, or `nil` when it is not.
    ///
    /// - Parameters:
    ///   - hadAudibleSound: Whether any track passed `AudioProbe.containsAudibleSound`.
    ///   - engine: The recogniser that produced — or failed to produce — the transcript.
    public static func reasonForEmptyTranscript(
        segments: [TranscriptSegment],
        duration: TimeInterval,
        hadAudibleSound: Bool,
        engine: TranscriptionEngine
    ) -> EmptyTranscriptReason? {
        guard segments.isEmpty else { return nil }
        // Checked first: a muted microphone also produces a short file, and sending someone off
        // to record for longer when nothing was captured at all wastes the next attempt too.
        guard hadAudibleSound else { return .noAudibleSound }
        guard duration < engine.shortestReliableAudio else { return .noSpeechRecognized }
        return .tooShort(duration: duration, engine: engine)
    }
}

extension TranscriptionEngine {
    /// The shortest audio this engine was measured to transcribe, in seconds.
    ///
    /// Measured with Korean speech at 16 kHz mono, through `voicelog-eval --in-person`:
    ///
    ///   apple           0.79s produced text; 0.22s produced nothing.
    ///   whisperLargeV3  1.44s produced text; 0.96s and 0.88s produced nothing.
    ///   parakeetV3      refuses anything under 0.30s by its own contract, and says so.
    ///
    /// The real boundary sits somewhere below each figure — for Whisper, between 0.96s and
    /// 1.44s. These are deliberately the *observed working* values rather than a midpoint of
    /// the uncertain range: used only to word an explanation, an over-estimate costs nothing,
    /// while an under-estimate would leave the original silent failure unexplained.
    public var shortestReliableAudio: TimeInterval {
        switch self {
        case .apple: return 0.79
        case .whisperLargeV3: return 1.44
        // Not measured but declared: this one is the library's own stated floor, so it is read
        // from there rather than copied, and cannot drift away from the check that enforces it.
        case .parakeetV3: return ParakeetTranscriber.minimumAudioDuration
        // Not measured; TinyASR uses VAD internally, so very short clips may produce nothing.
        case .tinyasr: return 0.30
        }
    }
}
