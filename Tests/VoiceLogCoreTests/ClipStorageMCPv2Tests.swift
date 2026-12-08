import AVFoundation
import Foundation
import Testing
@testable import VoiceLogCore

private func writeSyntheticSineWAV(to url: URL, durationSeconds: Double, sampleRate: Double = 16_000)
    throws
{
    let frameCount = AVAudioFrameCount(durationSeconds * sampleRate)
    let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
    buffer.frameLength = frameCount
    let samples = buffer.floatChannelData![0]
    for i in 0..<Int(frameCount) {
        samples[i] = 0.25 * sin(Float(2.0 * Double.pi * 440.0 * Double(i) / sampleRate))
    }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]
    let file = try AVAudioFile(
        forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
}

@Suite("Audio Clip Export & Trim")
struct AudioClipEditorTests {

    @Test("Exports a segment audio clip as M4A with accurate duration")
    func exportsM4AClip() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_clip_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("source.wav")
        let clip = dir.appendingPathComponent("clip.m4a")
        try writeSyntheticSineWAV(to: src, durationSeconds: 5.0)

        try await AudioClipEditor.exportClip(from: src, start: 1.0, end: 3.0, to: clip)
        let audio = try AVAudioFile(forReading: clip)
        let dur = Double(audio.length) / audio.processingFormat.sampleRate
        #expect(dur >= 1.8 && dur <= 2.3)
    }

    @Test("Trims recording tracks in-place and shifts segment, bookmark, and chapter timestamps")
    func trimsRecordingAndShiftsTimestamps() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_trim_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = RecordingStore(rootDirectory: root)
        let id = UUID()
        let recDir = try await store.makeRecordingDirectory(id: id)
        let micURL = recDir.appendingPathComponent("mic.wav")
        try writeSyntheticSineWAV(to: micURL, durationSeconds: 6.0)

        let rec = Recording(
            id: id,
            title: "Trim Me",
            duration: 6.0,
            localeIdentifier: "ko-KR",
            microphoneTrackFilename: "mic.wav",
            speakers: [.localUser(displayName: "나")],
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: Speaker.localUserID,
                    range: TimeRange(start: 0.2, end: 1.0), text: "Early noise", isFinal: true),
                TranscriptSegment(
                    track: .microphone, speakerID: Speaker.localUserID,
                    range: TimeRange(start: 2.0, end: 4.5), text: "Main point", isFinal: true),
                TranscriptSegment(
                    track: .microphone, speakerID: Speaker.localUserID,
                    range: TimeRange(start: 5.2, end: 5.8), text: "Trailing bye", isFinal: true),
            ],
            bookmarks: [
                RecordingBookmark(time: 0.5, note: "dropped"),
                RecordingBookmark(time: 3.0, note: "kept"),
            ],
            chapters: [
                RecordingChapter(startTime: 2.5, title: "Core Topic")
            ])
        try await store.save(rec)

        let trimmed = try await AudioClipEditor.trimRecording(
            rec, in: store, keepingStart: 1.5, keepingEnd: 5.0)

        #expect(abs(trimmed.duration - 3.5) < 0.25)
        #expect(trimmed.segments.count == 1)
        #expect(trimmed.segments[0].text == "Main point")
        #expect(abs(trimmed.segments[0].range.start - 0.5) < 0.05)
        #expect(trimmed.bookmarkList.count == 1)
        #expect(abs(trimmed.bookmarkList[0].time - 1.5) < 0.05)
        #expect(trimmed.chapterList.count == 1)
        #expect(abs(trimmed.chapterList[0].startTime - 1.0) < 0.05)

        let trimmedAudio = try AVAudioFile(forReading: micURL)
        let audioDur = Double(trimmedAudio.length) / trimmedAudio.processingFormat.sampleRate
        #expect(abs(audioDur - 3.5) < 0.2)
    }
}

@Suite("Library Storage & Backup")
struct LibraryStorageManagerTests {

    @Test("Analyzes usage, cleans old audio preserving transcript, and round-trips ZIP backup")
    func storageAnalyzeCleanAndBackupRestore() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_storage_test_\(UUID().uuidString)", isDirectory: true)
        let restoreRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_restore_dest_\(UUID().uuidString)", isDirectory: true)
        let backupZip = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_backup_\(UUID().uuidString).zip")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: restoreRoot)
            try? FileManager.default.removeItem(at: backupZip)
        }

        let store = RecordingStore(rootDirectory: root)
        let now = Date()

        let oldID = UUID()
        let oldDir = try await store.makeRecordingDirectory(id: oldID)
        try writeSyntheticSineWAV(
            to: oldDir.appendingPathComponent("mic.wav"), durationSeconds: 2.0)
        let oldRec = Recording(
            id: oldID,
            title: "Old Meeting",
            createdAt: now.addingTimeInterval(-45 * 86_400),
            duration: 2.0,
            localeIdentifier: "ko-KR",
            microphoneTrackFilename: "mic.wav",
            speakers: [.localUser(displayName: "나")],
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: Speaker.localUserID,
                    range: TimeRange(start: 0, end: 2), text: "Important note preserved",
                    isFinal: true)
            ])
        try await store.save(oldRec)

        let recentID = UUID()
        let recentDir = try await store.makeRecordingDirectory(id: recentID)
        try writeSyntheticSineWAV(
            to: recentDir.appendingPathComponent("mic.wav"), durationSeconds: 1.0)
        let recentRec = Recording(
            id: recentID,
            title: "Recent Meeting",
            createdAt: now.addingTimeInterval(-2 * 86_400),
            duration: 1.0,
            localeIdentifier: "ko-KR",
            microphoneTrackFilename: "mic.wav")
        try await store.save(recentRec)

        let all = try await store.list()
        let summary = await LibraryStorageManager.analyze(
            recordings: all, in: store, olderThanDays: 30, now: now)
        #expect(summary.recordingCount == 2)
        #expect(summary.wavRecordingCount == 2)
        #expect(summary.audioBytes > 50_000)
        #expect(summary.estimatedSavingsBytes > 40_000)
        #expect(summary.olderAudioRecordingCount == 1)

        // Backup before cleanup
        let backedUp = try await LibraryStorageManager.createBackupArchive(
            from: store, to: backupZip)
        #expect(backedUp == 2)
        #expect(FileManager.default.fileExists(atPath: backupZip.path))

        // Delete audio older than 30 days -> old audio deleted, transcript preserved, recent kept
        let cleaned = try await LibraryStorageManager.deleteAudioOlderThan(
            days: 30, in: store, now: now)
        #expect(cleaned.cleanedCount == 1)
        #expect(cleaned.freedBytes > 30_000)
        let reloadedOld = try await store.load(id: oldID)
        #expect(reloadedOld.microphoneTrackFilename == nil)
        #expect(reloadedOld.segments.first?.text == "Important note preserved")

        // Restore backup into a brand-new store
        let restoredStore = RecordingStore(rootDirectory: restoreRoot)
        let restoredCount = try await LibraryStorageManager.restoreBackupArchive(
            from: backupZip, into: restoredStore)
        #expect(restoredCount == 2)
        let restoredList = try await restoredStore.list()
        #expect(restoredList.count == 2)
        let restoredOld = try await restoredStore.load(id: oldID)
        #expect(restoredOld.microphoneTrackFilename == "mic.wav")
    }
}

@Suite("MCPServer v2 Tools")
struct MCPServerV2Tests {

    private func decodeToolPayload(_ responseLine: String?) throws -> [String: Any] {
        let data = try #require(responseLine?.data(using: .utf8))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try #require(root["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let textData = try #require(text.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: textData) as? [String: Any])
    }

    @Test("Supports action item CRUD, highlights/bookmarks listing, and speaker/date filters")
    func mcpV2ToolsWorkEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_mcpv2_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = RecordingStore(rootDirectory: root)
        let id = UUID()
        let rec = Recording(
            id: id,
            title: "Architecture Review",
            createdAt: ISO8601DateFormatter().date(from: "2026-12-05T10:00:00Z")!,
            duration: 300,
            localeIdentifier: "en-US",
            speakers: [
                .localUser(displayName: "Sunhyung"),
                Speaker(id: "s1", displayName: "Minsoo", track: .system, colorIndex: 1),
            ],
            segments: [
                TranscriptSegment(
                    track: .system, speakerID: "s1",
                    range: TimeRange(start: 10, end: 20),
                    text: "We will migrate storage to SQLite next sprint.",
                    isFinal: true,
                    highlight: .green)
            ],
            bookmarks: [RecordingBookmark(time: 12, note: "Key decision")])
        try await store.save(rec)

        let server = MCPServer(store: store)

        // 1. Add action item
        let addResp = await server.handleLine(
            """
            {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_action_item","arguments":{"recording_id":"\(id.uuidString)","text":"Draft migration RFC","owner":"Minsoo","due_date":"Friday"}}}
            """)
        let added = try decodeToolPayload(addResp)
        let itemID = try #require(added["item_id"] as? String)
        #expect(!itemID.isEmpty)

        // 2. List open action items filtered by owner
        let listResp = await server.handleLine(
            """
            {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_action_items","arguments":{"status":"open","owner":"Minsoo"}}}
            """)
        let listed = try decodeToolPayload(listResp)
        #expect((listed["count"] as? Int) == 1)

        // 3. Complete action item
        let toggleResp = await server.handleLine(
            """
            {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"toggle_action_item","arguments":{"recording_id":"\(id.uuidString)","item_id":"\(itemID)","completed":true}}}
            """)
        let toggled = try decodeToolPayload(toggleResp)
        #expect((toggled["is_completed"] as? Bool) == true)

        let openAfter = try decodeToolPayload(
            await server.handleLine(
                """
                {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_action_items","arguments":{"status":"open"}}}
                """))
        #expect((openAfter["count"] as? Int) == 0)

        // 4. List highlights & bookmarks
        let hlResp = try decodeToolPayload(
            await server.handleLine(
                """
                {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"list_highlights","arguments":{"color":"green"}}}
                """))
        #expect((hlResp["highlight_count"] as? Int) == 1)
        #expect((hlResp["bookmark_count"] as? Int) == 1)

        // 5. Speaker + date range filter on list_recordings
        let matchResp = try decodeToolPayload(
            await server.handleLine(
                """
                {"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"list_recordings","arguments":{"speaker":"Minsoo","after":"2026-12-01","before":"2026-12-10"}}}
                """))
        #expect((matchResp["total"] as? Int) == 1)

        let missResp = try decodeToolPayload(
            await server.handleLine(
                """
                {"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"list_recordings","arguments":{"speaker":"Minsoo","after":"2026-12-06"}}}
                """))
        #expect((missResp["total"] as? Int) == 0)
    }
}
