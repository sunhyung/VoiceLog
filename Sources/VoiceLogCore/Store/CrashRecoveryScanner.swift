import AVFoundation
import Foundation

/// An unfinished recording folder left on disk without `meta.json` (for example after an
/// unexpected app termination or power loss mid-meeting).
public struct OrphanedRecording: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let directory: URL
    public let createdAt: Date
    public let microphoneTrackURL: URL?
    public let systemTrackURL: URL?
    public let estimatedDuration: TimeInterval

    public init(
        id: UUID,
        directory: URL,
        createdAt: Date,
        microphoneTrackURL: URL?,
        systemTrackURL: URL?,
        estimatedDuration: TimeInterval
    ) {
        self.id = id
        self.directory = directory
        self.createdAt = createdAt
        self.microphoneTrackURL = microphoneTrackURL
        self.systemTrackURL = systemTrackURL
        self.estimatedDuration = estimatedDuration
    }
}

/// Scans `RecordingStore` on launch for interrupted recording directories that hold audible track
/// files without a saved `meta.json` so users can recover and transcribe them in one click.
public enum CrashRecoveryScanner {

    /// Minimum audio length in seconds to offer recovery (ignores empty/cancelled starts).
    public static let minimumRecoverableDuration: TimeInterval = 1.0

    public static func scan(
        in store: RecordingStore,
        excludingID: UUID? = nil
    ) async -> [OrphanedRecording] {
        let recordingsDir = await store.recordingsDirectoryURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: recordingsDir.path) else { return [] }

        guard
            let folders = try? fm.contentsOfDirectory(
                at: recordingsDir,
                includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
                options: [.skipsHiddenFiles])
        else { return [] }

        var results: [OrphanedRecording] = []

        for folder in folders {
            guard let uuid = UUID(uuidString: folder.lastPathComponent), uuid != excludingID else {
                continue
            }
            let metaURL = folder.appendingPathComponent(RecordingStore.metadataFilename)
            guard !fm.fileExists(atPath: metaURL.path) else { continue }

            let micURL = existingTrackURL(in: folder, stem: "mic")
            let sysURL = existingTrackURL(in: folder, stem: "system")
            guard micURL != nil || sysURL != nil else { continue }

            let micDur = micURL.map(audioDuration(at:)) ?? 0
            let sysDur = sysURL.map(audioDuration(at:)) ?? 0
            let duration = max(micDur, sysDur)
            guard duration >= minimumRecoverableDuration else { continue }

            let createdAt =
                (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? (try? (micURL ?? sysURL)?.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? Date()

            results.append(
                OrphanedRecording(
                    id: uuid,
                    directory: folder,
                    createdAt: createdAt,
                    microphoneTrackURL: micURL,
                    systemTrackURL: sysURL,
                    estimatedDuration: duration))
        }

        return results.sorted { $0.createdAt > $1.createdAt }
    }

    public static func discard(_ orphan: OrphanedRecording) throws {
        if FileManager.default.fileExists(atPath: orphan.directory.path) {
            try FileManager.default.removeItem(at: orphan.directory)
        }
    }

    private static func existingTrackURL(in directory: URL, stem: String) -> URL? {
        let fm = FileManager.default
        for ext in ["wav", "m4a"] {
            let candidate = directory.appendingPathComponent("\(stem).\(ext)")
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func audioDuration(at url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url),
            file.fileFormat.sampleRate > 0
        else { return 0 }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}
