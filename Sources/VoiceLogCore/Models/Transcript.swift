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

/// A run of consecutive words attributed to one speaker.
public struct TranscriptSegment: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var track: AudioTrack
    public var speakerID: String
    public var range: TimeRange
    public var text: String
    /// `false` while the recognizer may still revise this text (live "volatile" results).
    public var isFinal: Bool

    public init(
        id: UUID = UUID(),
        track: AudioTrack,
        speakerID: String,
        range: TimeRange,
        text: String,
        isFinal: Bool
    ) {
        self.id = id
        self.track = track
        self.speakerID = speakerID
        self.range = range
        self.text = text
        self.isFinal = isFinal
    }
}

/// One speaker's identity within a recording.
public struct Speaker: Identifiable, Codable, Hashable, Sendable {
    /// Stable identifier. `Speaker.localUserID` for the microphone owner,
    /// `"system-<n>"` for each voice the diarizer separates out of the system track.
    public var id: String
    public var displayName: String
    public var track: AudioTrack
    /// Index into the UI palette, so a speaker keeps the same colour across views.
    public var colorIndex: Int

    public static let localUserID = "me"

    public init(id: String, displayName: String, track: AudioTrack, colorIndex: Int) {
        self.id = id
        self.displayName = displayName
        self.track = track
        self.colorIndex = colorIndex
    }

    public static func localUser(displayName: String = "나") -> Speaker {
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
