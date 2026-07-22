import Foundation
import Testing

@testable import VoiceLogCore

/// A throwaway root under the system temp directory, removed when the test finishes.
private final class TemporaryRoot {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

private func sampleRecording(
    id: UUID = UUID(),
    title: String = "주간 회의",
    createdAt: Date = Date(timeIntervalSince1970: 1_784_818_800)
) -> Recording {
    Recording(
        id: id,
        title: title,
        createdAt: createdAt,
        duration: 1812.5,
        localeIdentifier: "ko-KR",
        microphoneTrackFilename: "mic.wav",
        systemTrackFilename: "system.wav",
        speakers: [
            Speaker(id: "me", displayName: "나", track: .microphone, colorIndex: 0),
            Speaker(id: "system-1", displayName: "참석자 1", track: .system, colorIndex: 1),
        ],
        segments: [
            TranscriptSegment(
                track: .microphone, speakerID: "me",
                range: TimeRange(start: 12.5, end: 15.2), text: "안녕하세요", isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: 16.0, end: 19.0), text: "반갑습니다", isFinal: true),
        ])
}

@Suite("RecordingStore")
struct RecordingStoreTests {

    @Test("a saved recording loads back identically")
    func saveLoadRoundTrip() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)
        let original = sampleRecording()

        try await store.save(original)
        let loaded = try await store.load(id: original.id)

        #expect(loaded == original)
    }

    @Test("listing an empty library returns nothing rather than failing")
    func listEmpty() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)

        #expect(try await store.list().isEmpty)
    }

    @Test("recordings are listed newest first")
    func listSortedNewestFirst() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)

        let older = sampleRecording(
            title: "먼저", createdAt: Date(timeIntervalSince1970: 1_000_000))
        let newer = sampleRecording(
            title: "나중", createdAt: Date(timeIntervalSince1970: 2_000_000))
        try await store.save(older)
        try await store.save(newer)

        #expect(try await store.list().map(\.title) == ["나중", "먼저"])
    }

    @Test("loading an unknown id reports not found")
    func loadMissing() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)

        await #expect(throws: RecordingStore.StoreError.self) {
            _ = try await store.load(id: UUID())
        }
    }

    @Test("deleting removes the whole recording folder")
    func deleteRemovesFolder() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)
        let recording = sampleRecording()
        try await store.save(recording)

        let directory = await store.directory(for: recording.id)
        #expect(FileManager.default.fileExists(atPath: directory.path))

        try await store.delete(id: recording.id)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test("a folder without metadata is skipped instead of breaking the listing")
    func corruptFolderSkipped() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)
        let good = sampleRecording(title: "정상")
        try await store.save(good)

        let orphan = root.url
            .appendingPathComponent("Recordings", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)

        #expect(try await store.list().map(\.title) == ["정상"])
    }

    @Test("a renamed speaker survives a save and reload")
    func renamedSpeakerPersists() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)
        let original = sampleRecording()
        try await store.save(original)

        // What the user does after an in-person meeting: label one voice as themselves.
        try await store.save(original.renamingSpeaker(withID: "system-1", to: "나"))
        let reloaded = try await store.load(id: original.id)

        #expect(reloaded.speaker(withID: "system-1")?.displayName == "나")
        // Renaming must touch neither the other speakers nor the transcript.
        #expect(reloaded.speaker(withID: "me")?.displayName == "나")
        #expect(reloaded.segments == original.segments)
    }

    @Test("track URLs resolve inside the recording's own folder")
    func trackURLsAreLocal() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)
        let recording = sampleRecording()

        let micURL = await store.trackURL(for: recording, track: .microphone)
        let directory = await store.directory(for: recording.id)

        #expect(micURL == directory.appendingPathComponent("mic.wav"))
    }

    @Test("a track that was not recorded has no URL")
    func missingTrackHasNoURL() async throws {
        let root = try TemporaryRoot()
        let store = RecordingStore(rootDirectory: root.url)
        var recording = sampleRecording()
        recording.systemTrackFilename = nil

        #expect(await store.trackURL(for: recording, track: .system) == nil)
    }
}

@Suite("MarkdownExporter")
struct MarkdownExporterTests {

    @Test("timecode uses mm:ss below an hour")
    func timecodeShort() {
        #expect(MarkdownExporter.timecode(0) == "00:00")
        #expect(MarkdownExporter.timecode(12.9) == "00:12")
        #expect(MarkdownExporter.timecode(605) == "10:05")
    }

    @Test("timecode widens to h:mm:ss past an hour")
    func timecodeLong() {
        #expect(MarkdownExporter.timecode(3723) == "1:02:03")
    }

    @Test("negative time is clamped rather than rendering a minus sign")
    func timecodeNegative() {
        #expect(MarkdownExporter.timecode(-5) == "00:00")
    }

    @Test("export includes the title, speakers, and every segment with its speaker")
    func exportStructure() {
        let markdown = MarkdownExporter.export(
            sampleRecording(), locale: Locale(identifier: "ko-KR"),
            timeZone: TimeZone(identifier: "UTC")!)

        #expect(markdown.hasPrefix("# 주간 회의"))
        #expect(markdown.contains("- **참석자**: 나, 참석자 1"))
        #expect(markdown.contains("**[00:12] 나**"))
        #expect(markdown.contains("안녕하세요"))
        #expect(markdown.contains("**[00:16] 참석자 1**"))
        #expect(markdown.contains("반갑습니다"))
    }

    @Test("an empty transcript exports a placeholder instead of a bare header")
    func exportEmptyTranscript() {
        var recording = sampleRecording()
        recording.segments = []

        let markdown = MarkdownExporter.export(recording)

        #expect(markdown.contains("전사된 내용이 없습니다"))
    }

    @Test("a segment whose speaker is missing from the roster still exports")
    func exportUnknownSpeaker() {
        var recording = sampleRecording()
        recording.speakers = []

        let markdown = MarkdownExporter.export(recording)

        #expect(markdown.contains("**[00:12] me**"))
    }
}
