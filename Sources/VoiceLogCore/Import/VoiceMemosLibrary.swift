import AVFoundation
import Foundation
import SQLite3

/// A single recording discovered in macOS's Apple Voice Memos library.
public struct VoiceMemoItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { filename }
    public let url: URL
    public let filename: String
    public let title: String
    public let createdAt: Date
    public let duration: TimeInterval
    public let fileSize: Int64

    public init(
        url: URL,
        filename: String,
        title: String,
        createdAt: Date,
        duration: TimeInterval,
        fileSize: Int64
    ) {
        self.url = url
        self.filename = filename
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.fileSize = fileSize
    }
}

/// Outcome of scanning Apple's local Voice Memos directory.
public enum VoiceMemosScanResult: Equatable, Sendable {
    case loaded([VoiceMemoItem])
    /// macOS TCC blocked reading the Group Container folder; prompt the user to grant access.
    case permissionRequired(URL)
    /// Voice Memos directory does not exist on this Mac yet.
    case notFound
}

/// Reads local and iCloud-synced recordings from Apple's Voice Memos app on macOS.
///
/// Inspects `CloudRecordings.db` strictly read-only to recover user-given titles, durations,
/// and creation timestamps while skipping items in "Recently Deleted", and falls back cleanly
/// to filesystem + `AVAudioFile` metadata if the database is absent or unreadable.
public enum VoiceMemosLibrary {

    private static let supportedAudioExtensions: Set<String> = ["m4a", "mp3", "wav", "caf", "aac"]

    /// Standard Apple Voice Memos Recordings directory on macOS 14/15/26 (with legacy fallback).
    public static func defaultDirectoryURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL {
        let modern = homeDirectory
            .appendingPathComponent("Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings", isDirectory: true)
        if fileManager.fileExists(atPath: modern.path) {
            return modern
        }
        let legacy = homeDirectory
            .appendingPathComponent("Library/Application Support/com.apple.voicememos/Recordings", isDirectory: true)
        if fileManager.fileExists(atPath: legacy.path) {
            return legacy
        }
        return modern
    }

    /// Scans `directory` (or macOS's default Voice Memos directory) and returns all non-deleted
    /// voice memos sorted newest-first.
    public static func scan(
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) -> VoiceMemosScanResult {
        let target = directory ?? defaultDirectoryURL(fileManager: fileManager)

        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: target,
                includingPropertiesForKeys: [
                    .isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
                ],
                options: [.skipsHiddenFiles])
        } catch let error as NSError {
            if isPermissionError(error) {
                return .permissionRequired(target)
            }
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
                return .notFound
            }
            if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                return .notFound
            }
            return .permissionRequired(target)
        }

        let dbURL = target.appendingPathComponent("CloudRecordings.db")
        let metadataByFilename = readDatabaseMetadata(at: dbURL, fileManager: fileManager)

        var items: [VoiceMemoItem] = []
        for url in entries {
            let ext = url.pathExtension.lowercased()
            guard supportedAudioExtensions.contains(ext) else { continue }

            let filename = url.lastPathComponent
            let dbMeta = metadataByFilename[filename]
            if dbMeta?.isDeleted == true { continue }

            let resourceValues = try? url.resourceValues(
                forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
            let fileSize = Int64(resourceValues?.fileSize ?? 0)
            guard fileSize > 0 else { continue }

            let createdAt =
                dbMeta?.createdAt
                ?? parseFilenameDate(filename)
                ?? resourceValues?.creationDate
                ?? resourceValues?.contentModificationDate
                ?? Date()

            let duration: TimeInterval
            if let dbDuration = dbMeta?.duration, dbDuration > 0 {
                duration = dbDuration
            } else {
                duration = readAudioDuration(at: url)
            }

            let title = cleanedTitle(
                encryptedTitle: dbMeta?.encryptedTitle,
                customLabel: dbMeta?.customLabel,
                filename: filename,
                createdAt: createdAt)

            items.append(
                VoiceMemoItem(
                    url: url,
                    filename: filename,
                    title: title,
                    createdAt: createdAt,
                    duration: duration,
                    fileSize: fileSize))
        }

        items.sort { $0.createdAt > $1.createdAt }
        return .loaded(items)
    }

    // MARK: - Title & Date Helpers

    /// Parses Apple Voice Memos' canonical filename timestamp (`YYYYMMDD HHMMSS-HASH.m4a`).
    public static func parseFilenameDate(_ filename: String) -> Date? {
        let stem = (filename as NSString).deletingPathExtension
        guard stem.count >= 15 else { return nil }
        let prefix = String(stem.prefix(15))
        return filenameDateFormatter.date(from: prefix)
    }

    /// Picks the cleanest human-readable title from Voice Memos database fields or filename.
    public static func cleanedTitle(
        encryptedTitle: String?,
        customLabel: String?,
        filename: String,
        createdAt: Date
    ) -> String {
        if let encrypted = encryptedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
            !encrypted.isEmpty
        {
            return encrypted
        }
        if let custom = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
            !custom.isEmpty,
            !looksLikeTimestampLabel(custom)
        {
            return custom
        }
        let stem = (filename as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !stem.isEmpty, parseFilenameDate(filename) == nil {
            return stem
        }
        return Recording.defaultTitle(for: createdAt)
    }

    /// Apple often fills `ZCUSTOMLABEL` with an ISO-8601 UTC timestamp (`2026-12-07T06:15:00Z`)
    /// when a memo has no custom title.
    private static func looksLikeTimestampLabel(_ text: String) -> Bool {
        let iso = ISO8601DateFormatter()
        if iso.date(from: text) != nil { return true }
        return filenameDateFormatter.date(from: String(text.prefix(15))) != nil
    }

    private static let filenameDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd HHmmss"
        return f
    }()

    private static func readAudioDuration(at url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url),
            file.processingFormat.sampleRate > 0
        else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private static func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain
            && (error.code == Int(EPERM) || error.code == Int(EACCES))
        {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }

    // MARK: - Read-Only SQLite Inspection

    private struct DBMetadata {
        let encryptedTitle: String?
        let customLabel: String?
        let duration: TimeInterval?
        let createdAt: Date?
        let isDeleted: Bool
    }

    /// Reads `ZCLOUDRECORDING` from a temporary snapshot of `CloudRecordings.db` so we never
    /// lock or write to Apple Voice Memos' live SQLite database.
    private static func readDatabaseMetadata(
        at dbURL: URL,
        fileManager: FileManager
    ) -> [String: DBMetadata] {
        guard fileManager.fileExists(atPath: dbURL.path) else { return [:] }

        let tempDir = fileManager.temporaryDirectory
            .appendingPathComponent("voicelog_vm_db_\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: tempDir) }

        let snapshotURL: URL
        do {
            try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let destDB = tempDir.appendingPathComponent("CloudRecordings.db")
            try fileManager.copyItem(at: dbURL, to: destDB)
            for suffix in ["-wal", "-shm"] {
                let sidecarSrc = URL(fileURLWithPath: dbURL.path + suffix)
                if fileManager.fileExists(atPath: sidecarSrc.path) {
                    let sidecarDst = URL(fileURLWithPath: destDB.path + suffix)
                    try? fileManager.copyItem(at: sidecarSrc, to: sidecarDst)
                }
            }
            snapshotURL = destDB
        } catch {
            // Fall back to direct read-only open if copying failed.
            snapshotURL = dbURL
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(snapshotURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
            let db
        else {
            if let db { sqlite3_close(db) }
            return [:]
        }
        defer { sqlite3_close(db) }

        let columns = tableColumns(in: db, table: "ZCLOUDRECORDING")
        guard columns.contains("ZPATH") else { return [:] }

        let hasEncryptedTitle = columns.contains("ZENCRYPTEDTITLE")
        let hasCustomLabel = columns.contains("ZCUSTOMLABEL")
        let hasDuration = columns.contains("ZDURATION")
        let hasDate = columns.contains("ZDATE")
        let hasEvictionDate = columns.contains("ZEVICTIONDATE")

        let selectCols = [
            "ZPATH",
            hasEncryptedTitle ? "ZENCRYPTEDTITLE" : "NULL",
            hasCustomLabel ? "ZCUSTOMLABEL" : "NULL",
            hasDuration ? "ZDURATION" : "NULL",
            hasDate ? "ZDATE" : "NULL",
            hasEvictionDate ? "ZEVICTIONDATE" : "NULL",
        ].joined(separator: ", ")

        let sql = "SELECT \(selectCols) FROM ZCLOUDRECORDING WHERE ZPATH IS NOT NULL;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return [:]
        }
        defer { sqlite3_finalize(stmt) }

        var map: [String: DBMetadata] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let rawPath = sqliteString(stmt, index: 0), !rawPath.isEmpty else { continue }
            let filename = (rawPath as NSString).lastPathComponent
            let encryptedTitle = sqliteString(stmt, index: 1)
            let customLabel = sqliteString(stmt, index: 2)
            let duration: TimeInterval? =
                sqlite3_column_type(stmt, 3) != SQLITE_NULL
                ? sqlite3_column_double(stmt, 3) : nil
            let createdAt: Date? =
                sqlite3_column_type(stmt, 4) != SQLITE_NULL
                ? Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 4)) : nil
            let isDeleted = sqlite3_column_type(stmt, 5) != SQLITE_NULL

            map[filename] = DBMetadata(
                encryptedTitle: encryptedTitle,
                customLabel: customLabel,
                duration: duration,
                createdAt: createdAt,
                isDeleted: isDeleted)
        }
        return map
    }

    private static func tableColumns(in db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK,
            let stmt
        else { return [] }
        defer { sqlite3_finalize(stmt) }

        var cols = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqliteString(stmt, index: 1) {
                cols.insert(name.uppercased())
            }
        }
        return cols
    }

    private static func sqliteString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
            let cStr = sqlite3_column_text(stmt, index)
        else { return nil }
        return String(cString: cStr)
    }
}
