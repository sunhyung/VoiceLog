import Foundation
import OSLog

/// Persists recordings as one self-contained folder each.
///
/// ```
/// <root>/Recordings/<uuid>/
///     meta.json     transcript, speakers, and metadata
///     mic.wav       local microphone track
///     system.wav    system-audio track
/// ```
///
/// Keeping the audio next to its transcript means a recording can be copied, backed up, or
/// deleted as a single unit, and nothing in `meta.json` points outside its own folder.
public actor RecordingStore {

    public enum StoreError: Error, LocalizedError {
        case notFound(UUID)

        public var errorDescription: String? {
            switch self {
            case .notFound(let id): return "No recording with id \(id) exists."
            }
        }
    }

    public static let metadataFilename = "meta.json"

    private let recordingsDirectory: URL
    private let log = Logger(subsystem: "app.voicelog", category: "RecordingStore")

    /// - Parameter rootDirectory: Defaults to `~/Library/Application Support/VoiceLog`.
    public init(rootDirectory: URL? = nil) {
        let root =
            rootDirectory
            ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceLog", isDirectory: true)
        self.recordingsDirectory = root.appendingPathComponent("Recordings", isDirectory: true)
    }

    public var recordingsDirectoryURL: URL { recordingsDirectory }
    public var rootDirectoryURL: URL { recordingsDirectory.deletingLastPathComponent() }

    public func directory(for id: UUID) -> URL {
        recordingsDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Creates (if needed) and returns the folder a recording's tracks should be written to.
    @discardableResult
    public func makeRecordingDirectory(id: UUID) throws -> URL {
        let url = directory(for: id)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    public func save(_ recording: Recording) throws {
        let directory = try makeRecordingDirectory(id: recording.id)
        let data = try Self.encoder.encode(recording)
        try data.write(
            to: directory.appendingPathComponent(Self.metadataFilename), options: .atomic)
        log.info("Saved recording \(recording.id.uuidString).")
    }

    public func load(id: UUID) throws -> Recording {
        let url = directory(for: id).appendingPathComponent(Self.metadataFilename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreError.notFound(id)
        }
        return try Self.decoder.decode(Recording.self, from: Data(contentsOf: url))
    }

    /// All recordings, newest first.
    ///
    /// A folder whose `meta.json` is missing or unreadable is skipped rather than failing the
    /// whole listing — one corrupt recording should not hide the rest of the library.
    public func list() throws -> [Recording] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: recordingsDirectory.path) else { return [] }

        let folders = try fileManager.contentsOfDirectory(
            at: recordingsDirectory, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])

        var recordings: [Recording] = []
        for folder in folders {
            let metadata = folder.appendingPathComponent(Self.metadataFilename)
            guard fileManager.fileExists(atPath: metadata.path) else { continue }
            do {
                recordings.append(
                    try Self.decoder.decode(Recording.self, from: Data(contentsOf: metadata)))
            } catch {
                log.error(
                    """
                    Skipping unreadable recording at \(folder.lastPathComponent): \
                    \(error.localizedDescription)
                    """)
            }
        }
        return recordings.sorted { $0.createdAt > $1.createdAt }
    }

    /// Removes the recording's folder, transcript and audio together.
    public func delete(id: UUID) throws {
        let url = directory(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreError.notFound(id)
        }
        try FileManager.default.removeItem(at: url)
        log.info("Deleted recording \(id.uuidString).")
    }

    /// Absolute URL of a track file, or `nil` when that track was not recorded.
    public func trackURL(for recording: Recording, track: AudioTrack) -> URL? {
        let filename =
            track == .microphone
            ? recording.microphoneTrackFilename : recording.systemTrackFilename
        return filename.map { directory(for: recording.id).appendingPathComponent($0) }
    }

    // MARK: - Coders

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
