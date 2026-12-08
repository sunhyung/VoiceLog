import Foundation

/// Aggregated disk-usage breakdown for VoiceLog's local library.
public struct LibraryStorageSummary: Equatable, Sendable {
    public let recordingCount: Int
    public let totalBytes: Int64
    public let audioBytes: Int64
    public let wavRecordingCount: Int
    public let wavBytes: Int64
    /// Estimated disk savings (~88%) if all uncompressed `.wav` tracks are encoded to 32 kbps `.m4a`.
    public let estimatedSavingsBytes: Int64
    public let olderAudioRecordingCount: Int
    public let olderAudioBytes: Int64

    public static let empty = LibraryStorageSummary(
        recordingCount: 0,
        totalBytes: 0,
        audioBytes: 0,
        wavRecordingCount: 0,
        wavBytes: 0,
        estimatedSavingsBytes: 0,
        olderAudioRecordingCount: 0,
        olderAudioBytes: 0)
}

/// Manages local library disk usage, WAV-to-M4A optimization, transcript-preserving audio cleanup,
/// and full `.zip` library backup & restore.
public enum LibraryStorageManager {

    public enum StorageError: Error, LocalizedError {
        case backupFailed(String)
        case restoreInvalidArchive

        public var errorDescription: String? {
            switch self {
            case .backupFailed(let detail):
                return L10n.tr("storage.error.backupFailed", detail)
            case .restoreInvalidArchive:
                return L10n.tr("storage.error.invalidBackup")
            }
        }
    }

    /// Scans `recordings` in `store` and computes disk usage, compressible WAV savings, and
    /// audio-only cleanup candidates older than `olderThanDays`.
    public static func analyze(
        recordings: [Recording],
        in store: RecordingStore,
        olderThanDays: Int = 30,
        now: Date = Date()
    ) async -> LibraryStorageSummary {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, olderThanDays)) * 86_400)

        var totalBytes: Int64 = 0
        var audioBytes: Int64 = 0
        var wavRecordingCount = 0
        var wavBytes: Int64 = 0
        var olderAudioRecordingCount = 0
        var olderAudioBytes: Int64 = 0

        for rec in recordings {
            let dir = await store.directory(for: rec.id)
            if let files = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
            {
                for file in files {
                    let size = fileSize(at: file)
                    totalBytes += size
                }
            }

            var recWav = false
            var recAudioBytes: Int64 = 0
            for track in [AudioTrack.microphone, AudioTrack.system] {
                guard let url = await store.trackURL(for: rec, track: track),
                    fm.fileExists(atPath: url.path)
                else { continue }
                let size = fileSize(at: url)
                audioBytes += size
                recAudioBytes += size
                if url.pathExtension.lowercased() == "wav" {
                    wavBytes += size
                    recWav = true
                }
            }
            if recWav { wavRecordingCount += 1 }
            if recAudioBytes > 0 && rec.createdAt < cutoff {
                olderAudioRecordingCount += 1
                olderAudioBytes += recAudioBytes
            }
        }

        // 16 kHz 16-bit PCM WAV (256 kbps) -> 32 kbps AAC saves ~87.5%.
        let estimatedSavings = Int64((Double(wavBytes) * 0.875).rounded())

        return LibraryStorageSummary(
            recordingCount: recordings.count,
            totalBytes: totalBytes,
            audioBytes: audioBytes,
            wavRecordingCount: wavRecordingCount,
            wavBytes: wavBytes,
            estimatedSavingsBytes: estimatedSavings,
            olderAudioRecordingCount: olderAudioRecordingCount,
            olderAudioBytes: olderAudioBytes)
    }

    /// Deletes only the audio track files for `recording` while keeping its transcript, AI notes,
    /// action items, highlights, bookmarks, and memos intact.
    @discardableResult
    public static func deleteAudioOnly(
        for recording: Recording,
        in store: RecordingStore
    ) async throws -> (recording: Recording, freedBytes: Int64) {
        let fm = FileManager.default
        var freed: Int64 = 0
        var urlsToDelete: [URL] = []

        for track in [AudioTrack.microphone, AudioTrack.system] {
            guard let url = await store.trackURL(for: recording, track: track),
                fm.fileExists(atPath: url.path)
            else { continue }
            freed += fileSize(at: url)
            urlsToDelete.append(url)
        }

        let updated = recording.clearingAudioTracks()
        try await store.save(updated)
        for url in urlsToDelete {
            try? fm.removeItem(at: url)
        }
        return (updated, freed)
    }

    /// Removes audio files (keeping transcripts & notes) for all recordings older than `days`.
    @discardableResult
    public static func deleteAudioOlderThan(
        days: Int,
        in store: RecordingStore,
        now: Date = Date()
    ) async throws -> (cleanedCount: Int, freedBytes: Int64) {
        let cutoff = now.addingTimeInterval(-TimeInterval(max(1, days)) * 86_400)
        let recordings = try await store.list()
        var count = 0
        var totalFreed: Int64 = 0

        for rec in recordings where rec.createdAt < cutoff {
            guard rec.microphoneTrackFilename != nil || rec.systemTrackFilename != nil else {
                continue
            }
            let (_, freed) = try await deleteAudioOnly(for: rec, in: store)
            if freed > 0 {
                count += 1
                totalFreed += freed
            }
        }
        return (count, totalFreed)
    }

    /// Archives the entire VoiceLog library directory (`Recordings/` + `voiceprints.json`) into a
    /// standard macOS `.zip` file using `/usr/bin/ditto` (streaming, safe for multi-GB libraries).
    @discardableResult
    public static func createBackupArchive(
        from store: RecordingStore,
        to zipURL: URL
    ) async throws -> Int {
        let root = await store.rootDirectoryURL
        let recordings = try await store.list()
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: zipURL.path) {
            try fm.removeItem(at: zipURL)
        }

        try await runDitto(arguments: ["-c", "-k", "--sequesterRsrc", root.path, zipURL.path])
        return recordings.count
    }

    /// Restores recordings (and voiceprints if present) from a `.zip` backup archive into `store`,
    /// merging by recording UUID without deleting unrelated local recordings.
    @discardableResult
    public static func restoreBackupArchive(
        from zipURL: URL,
        into store: RecordingStore
    ) async throws -> Int {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("voicelog_restore_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        try await runDitto(arguments: ["-x", "-k", zipURL.path, tempDir.path])

        // Locate the `Recordings` directory either at archive root or nested one folder down.
        let directRecordings = tempDir.appendingPathComponent("Recordings", isDirectory: true)
        let sourceRoot: URL
        if fm.fileExists(atPath: directRecordings.path) {
            sourceRoot = tempDir
        } else if let nested = (try? fm.contentsOfDirectory(
            at: tempDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ))?.first(where: {
            fm.fileExists(atPath: $0.appendingPathComponent("Recordings").path)
        }) {
            sourceRoot = nested
        } else {
            throw StorageError.restoreInvalidArchive
        }

        let sourceRecordings = sourceRoot.appendingPathComponent("Recordings", isDirectory: true)
        let destRecordings = await store.recordingsDirectoryURL
        let destRoot = await store.rootDirectoryURL
        try fm.createDirectory(at: destRecordings, withIntermediateDirectories: true)

        let folders = try fm.contentsOfDirectory(
            at: sourceRecordings, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

        var restoredCount = 0
        for folder in folders {
            let meta = folder.appendingPathComponent(RecordingStore.metadataFilename)
            guard fm.fileExists(atPath: meta.path) else { continue }
            let target = destRecordings.appendingPathComponent(
                folder.lastPathComponent, isDirectory: true)
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.copyItem(at: folder, to: target)
            restoredCount += 1
        }

        // Restore voiceprints.json if the backup includes one and destination doesn't already have it.
        let srcVoiceprints = sourceRoot.appendingPathComponent("voiceprints.json")
        let dstVoiceprints = destRoot.appendingPathComponent("voiceprints.json")
        if fm.fileExists(atPath: srcVoiceprints.path) && !fm.fileExists(atPath: dstVoiceprints.path)
        {
            try? fm.copyItem(at: srcVoiceprints, to: dstVoiceprints)
        }

        return restoredCount
    }

    // MARK: - Helpers

    private static func fileSize(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private static func runDitto(arguments: [String]) async throws {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = arguments
            let errPipe = Pipe()
            process.standardError = errPipe
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let msg = String(data: errData, encoding: .utf8) ?? "exit \(process.terminationStatus)"
                throw StorageError.backupFailed(msg.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }.value
    }
}
