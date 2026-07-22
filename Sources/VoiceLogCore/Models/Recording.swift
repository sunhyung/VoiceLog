import Foundation

/// One recorded meeting: its audio tracks, its transcript, and who was in it.
///
/// Track files are stored as *filenames* rather than absolute URLs so a recording folder
/// stays valid when it is moved, backed up, or restored under a different home directory.
public struct Recording: Identifiable, Codable, Hashable, Sendable {

    public var id: UUID
    public var title: String
    public var createdAt: Date
    /// Length of the recording in seconds.
    public var duration: TimeInterval
    /// BCP-47 identifier of the language the transcript was produced in, e.g. `"ko-KR"`.
    public var localeIdentifier: String
    /// Which recognizer produced `segments`. Optional so recordings written before the engine
    /// became selectable still decode; `nil` means "unknown, predates the setting".
    public var transcriptionEngine: TranscriptionEngine?
    public var microphoneTrackFilename: String?
    public var systemTrackFilename: String?
    public var speakers: [Speaker]
    public var segments: [TranscriptSegment]

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        localeIdentifier: String,
        transcriptionEngine: TranscriptionEngine? = nil,
        microphoneTrackFilename: String? = nil,
        systemTrackFilename: String? = nil,
        speakers: [Speaker] = [],
        segments: [TranscriptSegment] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.localeIdentifier = localeIdentifier
        self.transcriptionEngine = transcriptionEngine
        self.microphoneTrackFilename = microphoneTrackFilename
        self.systemTrackFilename = systemTrackFilename
        self.speakers = speakers
        self.segments = segments
    }

    public var locale: Locale { Locale(identifier: localeIdentifier) }

    public func speaker(withID id: String) -> Speaker? {
        speakers.first { $0.id == id }
    }

    /// Display name for `id`, falling back to the raw identifier for segments whose speaker
    /// is missing from the roster (possible if a transcript is edited by hand).
    public func displayName(forSpeakerID id: String) -> String {
        speaker(withID: id)?.displayName ?? id
    }

    /// A default title built from when the meeting happened.
    public static func defaultTitle(for date: Date, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
