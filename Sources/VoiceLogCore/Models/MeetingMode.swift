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
        case .remote: return "원격 회의"
        case .inPerson: return "대면 회의"
        case .soloNote: return "내 목소리만"
        }
    }

    public var summary: String {
        switch self {
        case .remote:
            return "Zoom·Teams 등. 내 마이크와 상대 음성을 각각 녹음해 화자를 정확히 나눕니다."
        case .inPerson:
            return "한 공간에서 마이크 하나로 녹음하고 화자를 나눕니다. 누가 '나'인지는 전사 후 직접 지정하세요."
        case .soloNote:
            return "혼자 말하는 메모. 화자분리를 건너뛰어 가장 빠릅니다."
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
