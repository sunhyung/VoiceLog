import Foundation

/// How the meeting reaches the Mac, and therefore how it must be captured and attributed.
///
/// This replaces three independent checkboxes (microphone / system audio / room diarization).
/// Those allowed eight combinations of which only three were coherent, and the wrong ones
/// failed silently: recording an in-person meeting with the remote-call settings attributes
/// every word to the local user without any error to notice.
public enum MeetingMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Zoom, Teams, Meet — remote participants arrive through the Mac's audio output.
    case remote
    /// Everyone in one room, sharing this Mac's microphone.
    case inPerson
    /// Just the local user: a voice memo, not a meeting.
    case soloNote

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .remote: return L10n.tr("원격 회의")
        case .inPerson: return L10n.tr("대면 회의")
        case .soloNote: return L10n.tr("내 목소리만")
        }
    }

    public var summary: String {
        switch self {
        case .remote:
            return L10n.tr("meetingMode.remote.summary")
        case .inPerson:
            return L10n.tr("meetingMode.inPerson.summary")
        case .soloNote:
            return L10n.tr("meetingMode.soloNote.summary")
        }
    }

    /// The local microphone is recorded in every mode — it is the one track that always
    /// carries something.
    public var capturesMicrophone: Bool { true }

    /// Only a remote call plays the other participants through this Mac. Capturing system
    /// audio otherwise just produces a silent track.
    public var capturesSystemAudio: Bool { self == .remote }

    /// Diarizing the microphone only makes sense when more than one person shares it.
    ///
    /// Running it on a single-speaker track is actively harmful: the most common diarizer
    /// error is splitting one person into two.
    public var diarizesMicrophoneTrack: Bool { self == .inPerson }

    /// Whether the local user can be identified without asking.
    ///
    /// Only a remote call separates the tracks physically, which is what makes "me vs. them"
    /// exact. In a shared room the app has no way to know which cluster is the person holding
    /// the Mac, so the transcript labels everyone alike until the user says otherwise.
    public var identifiesLocalUserAutomatically: Bool { self != .inPerson }
}
