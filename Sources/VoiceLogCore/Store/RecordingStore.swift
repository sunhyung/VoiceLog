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
    public static let customLibraryRootDefaultsKey = "VoiceLog.customLibraryRootPath"

    /// Default local storage root (`~/Library/Application Support/VoiceLog`).
    public static var defaultRootURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceLog", isDirectory: true)
    }

    /// Standard macOS iCloud Drive folder (`~/Library/Mobile Documents/com~apple~CloudDocs/VoiceLog`),
    /// or `nil` when iCloud Drive is not enabled on this Mac.
    public static var iCloudDriveRootURL: URL? {
        let cloudDocs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: cloudDocs.path) else { return nil }
        return cloudDocs.appendingPathComponent("VoiceLog", isDirectory: true)
    }

    /// Active library root resolved from UserDefaults override or the default Application Support path.
    public static func resolvedRootURL(defaults: UserDefaults = .standard) -> URL {
        if let customPath = defaults.string(forKey: customLibraryRootDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !customPath.isEmpty
        {
            return URL(fileURLWithPath: customPath, isDirectory: true)
        }
        return defaultRootURL
    }

    /// Copies existing recordings and `voiceprints.json` from `sourceRoot` into `destinationRoot`
    /// without overwriting newer files at the destination.
    @discardableResult
    public static func migrateLibrary(from sourceRoot: URL, to destinationRoot: URL) throws -> Int {
        guard sourceRoot.standardizedFileURL != destinationRoot.standardizedFileURL else { return 0 }
        let fm = FileManager.default
        let srcRecordings = sourceRoot.appendingPathComponent("Recordings", isDirectory: true)
        let dstRecordings = destinationRoot.appendingPathComponent("Recordings", isDirectory: true)
        try fm.createDirectory(at: dstRecordings, withIntermediateDirectories: true)

        var copied = 0
        if fm.fileExists(atPath: srcRecordings.path),
            let folders = try? fm.contentsOfDirectory(
                at: srcRecordings, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        {
            for folder in folders {
                let target = dstRecordings.appendingPathComponent(
                    folder.lastPathComponent, isDirectory: true)
                if !fm.fileExists(atPath: target.path) {
                    try fm.copyItem(at: folder, to: target)
                    copied += 1
                }
            }
        }

        let srcVP = sourceRoot.appendingPathComponent("voiceprints.json")
        let dstVP = destinationRoot.appendingPathComponent("voiceprints.json")
        if fm.fileExists(atPath: srcVP.path) && !fm.fileExists(atPath: dstVP.path) {
            try? fm.copyItem(at: srcVP, to: dstVP)
        }
        return copied
    }

    private let recordingsDirectory: URL
    private let log = Logger(subsystem: "app.voicelog", category: "RecordingStore")

    /// - Parameter rootDirectory: Defaults to `resolvedRootURL()` (custom/iCloud path if set,
    ///   otherwise `~/Library/Application Support/VoiceLog`).
    public init(rootDirectory: URL? = nil) {
        let root = rootDirectory ?? Self.resolvedRootURL()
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
