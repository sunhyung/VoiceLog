import AVFoundation
import Foundation
import SQLite3
import Testing

@testable import VoiceLogCore

@Suite("VoiceMemosLibrary")
struct VoiceMemosLibraryTests {

    private func writeTinyWav(to url: URL, seconds: Double = 2.0) throws {
        let format = try #require(
            AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let frames = AVAudioFrameCount(16_000 * seconds)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
    }

    @Test("Parses Apple Voice Memos filename timestamps and cleans database titles")
    func filenameDateAndTitleCleaning() throws {
        let parsed = try #require(
            VoiceMemosLibrary.parseFilenameDate("20261207 142035-AB12CD34.m4a"))
        let comps = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: parsed)
        #expect(comps.year == 2026)
        #expect(comps.month == 12)
        #expect(comps.day == 7)
        #expect(comps.hour == 14)
        #expect(comps.minute == 20)
        #expect(comps.second == 35)

        // Prefers ZENCRYPTEDTITLE over ZCUSTOMLABEL
        let t1 = VoiceMemosLibrary.cleanedTitle(
            encryptedTitle: "Client Coffee Chat",
            customLabel: "2026-12-07T06:15:00Z",
            filename: "20261207 142035-AB12CD34.m4a",
            createdAt: parsed)
        #expect(t1 == "Client Coffee Chat")

        // Uses ZCUSTOMLABEL when it's human text (not a raw ISO timestamp)
        let t2 = VoiceMemosLibrary.cleanedTitle(
            encryptedTitle: nil,
            customLabel: "Gangnam Meeting",
            filename: "20261207 142035-AB12CD34.m4a",
            createdAt: parsed)
        #expect(t2 == "Gangnam Meeting")

        // Ignores raw ISO timestamp ZCUSTOMLABEL and falls back cleanly
        let t3 = VoiceMemosLibrary.cleanedTitle(
            encryptedTitle: nil,
            customLabel: "2026-12-07T06:15:00Z",
            filename: "20261207 142035-AB12CD34.m4a",
            createdAt: parsed)
        #expect(t3 == Recording.defaultTitle(for: parsed))
    }

    @Test("Scans directory + CloudRecordings.db, skips recently deleted items, and sorts newest first")
    func scansSQLiteDatabaseAndAudioFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_vm_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let olderName = "20261205 100000-11111111.wav"
        let newerName = "20261207 153000-22222222.wav"
        let deletedName = "20261206 120000-33333333.wav"
        let fallbackName = "Standup Note.wav"

        try writeTinyWav(to: tempDir.appendingPathComponent(olderName), seconds: 1.5)
        try writeTinyWav(to: tempDir.appendingPathComponent(newerName), seconds: 2.0)
        try writeTinyWav(to: tempDir.appendingPathComponent(deletedName), seconds: 1.0)
        try writeTinyWav(to: tempDir.appendingPathComponent(fallbackName), seconds: 3.0)

        // Create a realistic CloudRecordings.db with ZCLOUDRECORDING table
        let dbURL = tempDir.appendingPathComponent("CloudRecordings.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let createSQL = """
            CREATE TABLE ZCLOUDRECORDING (
                ZPATH VARCHAR,
                ZENCRYPTEDTITLE VARCHAR,
                ZCUSTOMLABEL VARCHAR,
                ZDURATION FLOAT,
                ZDATE TIMESTAMP,
                ZEVICTIONDATE TIMESTAMP
            );
            INSERT INTO ZCLOUDRECORDING VALUES
                ('\(olderName)', 'Older Product Chat', NULL, 420.5, 786600000.0, NULL),
                ('\(newerName)', 'Latest Strategy Sync', '2026-12-07T06:30:00Z', 915.0, 786800000.0, NULL),
                ('\(deletedName)', 'Trashed Memo', NULL, 60.0, 786700000.0, 786750000.0);
            """
        #expect(sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK)

        let result = VoiceMemosLibrary.scan(directory: tempDir)
        guard case .loaded(let items) = result else {
            Issue.record("Expected .loaded scan result, got \(result)")
            return
        }

        // Trashed memo must be excluded; remaining 3 are present
        #expect(items.count == 3)
        #expect(!items.contains(where: { $0.filename == deletedName }))

        let newer = try #require(items.first(where: { $0.filename == newerName }))
        #expect(newer.title == "Latest Strategy Sync")
        #expect(abs(newer.duration - 915.0) < 0.1)

        let older = try #require(items.first(where: { $0.filename == olderName }))
        #expect(older.title == "Older Product Chat")
        #expect(abs(older.duration - 420.5) < 0.1)

        // File not listed in SQLite falls back to filename title and AVAudioFile duration
        let fallback = try #require(items.first(where: { $0.filename == fallbackName }))
        #expect(fallback.title == "Standup Note")
        #expect(abs(fallback.duration - 3.0) < 0.1)
    }

    @Test("Returns .notFound for a missing Voice Memos folder")
    func missingDirectoryReturnsNotFound() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_missing_vm_\(UUID().uuidString)", isDirectory: true)
        #expect(VoiceMemosLibrary.scan(directory: missing) == .notFound)
    }
}
