import Foundation

/// Which physical source a piece of audio came from.
///
/// Keeping the microphone and the system-audio mix in separate tracks is what makes
/// "me vs. everyone else" attribution exact rather than a guess: nothing the local user
/// says can appear on the system track, and vice versa.
public enum AudioTrack: String, Codable, Sendable, CaseIterable {
    /// The local user's microphone.
    case microphone
    /// Everything the Mac plays back — i.e. the remote meeting participants.
    case system
}

/// A single word (or CJK phrase chunk) with the time span it was spoken in.
public struct TimedWord: Codable, Hashable, Sendable {
    public var text: String
    public var range: TimeRange

    public init(text: String, range: TimeRange) {
        self.text = text
        self.range = range
    }
}

/// Semantic highlight color a user can apply to important transcript lines.
public enum HighlightColor: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case yellow
    case green
    case blue
    case pink

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .yellow: return L10n.tr("highlight.color.yellow")
        case .green: return L10n.tr("highlight.color.green")
        case .blue: return L10n.tr("highlight.color.blue")
        case .pink: return L10n.tr("highlight.color.pink")
        }
    }
}

/// A run of consecutive words attributed to one speaker.
public struct TranscriptSegment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var track: AudioTrack
    public var speakerID: String
    public var range: TimeRange
    public var text: String
    /// `false` while the recognizer may still revise this text (live "volatile" results).
    public var isFinal: Bool
    /// Optional user highlight marker (yellow/green/blue/pink). Optional for full backward
    /// compatibility with saved recordings.
    public var highlight: HighlightColor?

    public init(
        id: UUID = UUID(),
        track: AudioTrack,
        speakerID: String,
        range: TimeRange,
        text: String,
        isFinal: Bool,
        highlight: HighlightColor? = nil
    ) {
        self.id = id
        self.track = track
        self.speakerID = speakerID
        self.range = range
        self.text = text
        self.isFinal = isFinal
        self.highlight = highlight
    }
}

/// One speaker's identity within a recording.
///
/// Within a recording, and no further. There is no voiceprint here, so a team that meets every
/// week is seven anonymous 참석자 again each time and the names have to be typed again. That is
/// a real cost, and it was investigated rather than assumed away — the answer was to wait.
///
/// The machinery exists and fits. FluidAudio's offline pipeline already returns a mean
/// embedding per speaker in `DiarizationResult.speakerDatabase`, which this app currently
/// throws away; `SpeakerManager` matches an embedding against enrolled ones, and its own
/// `Speaker` is `Codable` with a name and an update count, built for exactly this. Measured on
/// the real meeting: all 256 dimensions line up, all seven enrol, each matches itself at
/// distance 0.000.
///
/// What is missing is not plumbing but truth. On that same meeting two of the seven — the two
/// who talk most — are one person the clusterer cut in half. The distance between their two
/// embedding clouds is 0.723 while the spread *inside* each is 0.735 and 0.628, so they overlap;
/// every other pair sits at 1.20 or more. Diarization distinguishes six voices there and was
/// told to produce seven. Enrolling from that would not remember a speaker, it would make a
/// wrong identity permanent — and a wrong name reads as authoritative in a way an anonymous one
/// never does. ``DiarizationEngine`` carries the numbers.
///
/// So the order has to be the other way round: let the user fix the speakers first, with
/// ``Recording/mergingSpeaker(withID:into:)`` and
/// ``Recording/assigningSpeaker(withID:toSegmentWithID:)``, and enrol from the corrected
/// result. Adding an embedding field before that would only give the mistake somewhere to live.
public struct Speaker: Identifiable, Codable, Hashable, Sendable {
    /// Stable identifier. `Speaker.localUserID` for the microphone owner,
    /// `"system-<n>"` for each voice the diarizer separates out of the system track.
    public var id: String
    public var displayName: String
    public var track: AudioTrack
    /// Index into the UI palette, so a speaker keeps the same colour across views.
    public var colorIndex: Int
    /// L2-normalized WeSpeaker embedding produced by diarization for this speaker, if available.
    ///
    /// Optional so recordings created before voiceprints existed (and manual or local-mic
    /// speakers) decode cleanly as `nil`. Kept per-recording so the user can fix/merge speakers
    /// first and explicitly enroll clean voiceprints into ``VoiceprintLibrary``.
    public var embedding: [Float]?

    public static let localUserID = "me"

    public init(
        id: String,
        displayName: String,
        track: AudioTrack,
        colorIndex: Int,
        embedding: [Float]? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.track = track
        self.colorIndex = colorIndex
        self.embedding = embedding
    }

    public static func localUser(displayName: String = L10n.tr("나")) -> Speaker {
        Speaker(id: localUserID, displayName: displayName, track: .microphone, colorIndex: 0)
    }
}

/// How a transcript is laid out for reading.
public enum TranscriptGrouping {

    /// Whether the segment at `index` should be labelled with its speaker's name.
    ///
    /// True only where the speaker changes. One person talking for two minutes arrives as a
    /// dozen segments, and stamping the name on every one turns the page into a column of the
    /// same word — a name carries information exactly where it changes.
    ///
    /// An out-of-range index answers `false` rather than trapping: the transcript can be
    /// replaced under a view that is midway through drawing it.
    public static func showsSpeaker(at index: Int, in segments: [TranscriptSegment]) -> Bool {
        guard segments.indices.contains(index) else { return false }
        guard index > 0 else { return true }
        return segments[index].speakerID != segments[index - 1].speakerID
    }
}

/// A speaker-labelled span produced by the diarizer, before it is matched to any text.
public struct DiarizedSpan: Codable, Hashable, Sendable {
    public var speakerID: String
    public var range: TimeRange

    public init(speakerID: String, range: TimeRange) {
        self.speakerID = speakerID
        self.range = range
    }
}
