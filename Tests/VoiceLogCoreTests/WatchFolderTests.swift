import Foundation
import Testing

@testable import VoiceLogCore

/// A throwaway directory under the system temp path. Never touches the real library.
private final class TempFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogWatchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @discardableResult
    func write(_ name: String, bytes: Int = 1024) throws -> URL {
        let file = url.appendingPathComponent(name)
        try Data(repeating: 0x41, count: bytes).write(to: file)
        return file
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

private func file(_ path: String, size: Int64, modified: TimeInterval = 0) -> WatchedFile {
    WatchedFile(
        url: URL(fileURLWithPath: path), size: size,
        modifiedAt: Date(timeIntervalSince1970: modified))
}

@Suite("WatchFolderScanner eligibility")
struct WatchFolderEligibilityTests {

    @Test("audio and video files are eligible")
    func mediaIsEligible() {
        for name in ["meeting.m4a", "call.mp3", "interview.wav", "standup.mp4", "clip.mov"] {
            #expect(WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/\(name)")))
        }
    }

    @Test("documents and unknown extensions are not")
    func nonMediaIsIgnored() {
        for name in ["notes.txt", "deck.pdf", "archive.zip", "script.swift"] {
            #expect(!WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/\(name)")))
        }
    }

    @Test("a file with no extension is skipped rather than probed")
    func extensionlessIsIgnored() {
        #expect(!WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/recording")))
    }

    @Test("dotfiles are metadata, not recordings")
    func dotfilesIgnored() {
        #expect(!WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/.DS_Store")))
        #expect(!WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/._meeting.m4a")))
    }

    @Test("a transfer still in flight is not treated as a media file")
    func inProgressDownloadsIgnored() {
        for name in [
            "meeting.m4a.download", "call.crdownload", "clip.mp4.part", "x.partial", "y.tmp",
        ] {
            #expect(!WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/\(name)")))
        }
    }

    @Test("the extension check ignores case")
    func caseInsensitive() {
        #expect(WatchFolderScanner.isEligible(URL(fileURLWithPath: "/tmp/MEETING.M4A")))
    }
}

@Suite("WatchFolderScanner.settled")
struct WatchFolderSettleTests {

    @Test("a file whose size has not changed since the last scan is ready")
    func unchangedFileIsSettled() {
        let previous = [file("/w/a.m4a", size: 100)]
        let current = [file("/w/a.m4a", size: 100)]

        #expect(WatchFolderScanner.settled(current: current, previous: previous).count == 1)
    }

    @Test("a file that grew between scans is still being copied")
    func growingFileIsNotSettled() {
        let previous = [file("/w/a.m4a", size: 100)]
        let current = [file("/w/a.m4a", size: 250)]

        #expect(WatchFolderScanner.settled(current: current, previous: previous).isEmpty)
    }

    @Test("a file seen for the first time waits one more scan")
    func newFileIsNotSettledImmediately() {
        let current = [file("/w/a.m4a", size: 100)]

        #expect(WatchFolderScanner.settled(current: current, previous: []).isEmpty)
    }

    @Test("a zero-byte placeholder is never settled, however long it sits there")
    func emptyFileIsNeverSettled() {
        let previous = [file("/w/a.m4a", size: 0)]
        let current = [file("/w/a.m4a", size: 0)]

        #expect(WatchFolderScanner.settled(current: current, previous: previous).isEmpty)
    }

    @Test("a file that disappeared between scans is not reported")
    func removedFileIsNotSettled() {
        let previous = [file("/w/a.m4a", size: 100), file("/w/b.m4a", size: 100)]
        let current = [file("/w/a.m4a", size: 100)]

        let settled = WatchFolderScanner.settled(current: current, previous: previous)
        #expect(settled.map(\.url.lastPathComponent) == ["a.m4a"])
    }

    @Test("one file settling does not hold up the others")
    func settledAndUnsettledCoexist() {
        let previous = [file("/w/done.m4a", size: 100), file("/w/copying.m4a", size: 10)]
        let current = [file("/w/done.m4a", size: 100), file("/w/copying.m4a", size: 90)]

        let settled = WatchFolderScanner.settled(current: current, previous: previous)
        #expect(settled.map(\.url.lastPathComponent) == ["done.m4a"])
    }
}

@Suite("WatchFolderScanner.scan")
struct WatchFolderScanTests {

    @Test("only eligible files in the folder itself are listed")
    func scanFiltersAndFlattens() throws {
        let folder = try TempFolder()
        try folder.write("meeting.m4a")
        try folder.write("notes.txt")
        try folder.write("partial.m4a.download")
        let nested = folder.url.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 64).write(to: nested.appendingPathComponent("deep.m4a"))

        let found = WatchFolderScanner.scan(folder.url)

        #expect(found.map(\.url.lastPathComponent) == ["meeting.m4a"])
    }

    @Test("scanning records the real size on disk")
    func scanReadsSize() throws {
        let folder = try TempFolder()
        try folder.write("meeting.m4a", bytes: 2048)

        let found = WatchFolderScanner.scan(folder.url)

        #expect(found.count == 1)
        #expect(found[0].size == 2048)
    }

    @Test("a folder that does not exist yields nothing rather than throwing")
    func missingFolderIsEmpty() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogMissing-\(UUID().uuidString)")

        #expect(WatchFolderScanner.scan(missing).isEmpty)
    }
}

@Suite("ImportLedger")
struct ImportLedgerTests {

    @Test("a recorded file is recognised, an unseen one is not")
    func recordsAndRecognises() {
        var ledger = ImportLedger()
        let seen = file("/w/a.m4a", size: 100, modified: 1_770_000_000)

        #expect(!ledger.contains(seen))
        ledger.record(seen)
        #expect(ledger.contains(seen))
        #expect(!ledger.contains(file("/w/b.m4a", size: 100, modified: 1_770_000_000)))
    }

    @Test("re-exporting over the same name is treated as a new file")
    func changedContentsIsNewFile() {
        var ledger = ImportLedger()
        ledger.record(file("/w/a.m4a", size: 100, modified: 1_770_000_000))

        // Same path, new size and timestamp — the user replaced the recording.
        #expect(!ledger.contains(file("/w/a.m4a", size: 220, modified: 1_770_000_500)))
    }

    @Test("sub-second timestamp jitter does not make a file look new")
    func subSecondJitterIsIgnored() {
        var ledger = ImportLedger()
        ledger.record(file("/w/a.m4a", size: 100, modified: 1_770_000_000.4))

        #expect(ledger.contains(file("/w/a.m4a", size: 100, modified: 1_770_000_000.9)))
    }

    @Test("recording the same file twice does not grow the ledger")
    func recordIsIdempotent() {
        var ledger = ImportLedger()
        let seen = file("/w/a.m4a", size: 100)
        ledger.record(seen)
        ledger.record(seen)

        #expect(ledger.count == 1)
    }

    @Test("the ledger is bounded, dropping the oldest entries first")
    func ledgerIsBounded() {
        var ledger = ImportLedger()
        let oldest = file("/w/0.m4a", size: 1)
        for index in 0...ImportLedger.capacity {
            ledger.record(file("/w/\(index).m4a", size: 1))
        }

        #expect(ledger.count == ImportLedger.capacity)
        #expect(!ledger.contains(oldest))
        #expect(ledger.contains(file("/w/\(ImportLedger.capacity).m4a", size: 1)))
    }

    @Test("filtering a batch keeps the unseen files in the order they arrived")
    func newFilesPreservesOrder() {
        var ledger = ImportLedger()
        let first = file("/w/1.m4a", size: 10)
        let second = file("/w/2.m4a", size: 20)
        let third = file("/w/3.m4a", size: 30)
        ledger.record(second)

        #expect(ledger.newFiles(among: [first, second, third]) == [first, third])
    }

    @Test("a batch that has all been seen filters down to nothing")
    func newFilesCanBeEmpty() {
        var ledger = ImportLedger()
        let seen = file("/w/1.m4a", size: 10)
        ledger.record(seen)

        #expect(ledger.newFiles(among: [seen]).isEmpty)
        #expect(ImportLedger().newFiles(among: []).isEmpty)
    }

    @Test("the ledger survives a round trip through storage")
    func ledgerRoundTrips() throws {
        var ledger = ImportLedger()
        let seen = file("/w/a.m4a", size: 100, modified: 1_770_000_000)
        ledger.record(seen)

        let data = try JSONEncoder().encode(ledger)
        let restored = try JSONDecoder().decode(ImportLedger.self, from: data)

        #expect(restored == ledger)
        #expect(restored.contains(seen))
    }
}

@Suite("FolderWatcher")
struct FolderWatcherTests {

    @Test("a file that appears is reported on the second poll, not the first")
    func settlesOverTwoPolls() async throws {
        let folder = try TempFolder()
        let watcher = FolderWatcher(directory: folder.url)
        try folder.write("meeting.m4a")

        #expect(await watcher.poll().isEmpty)
        #expect(await watcher.poll().map(\.url.lastPathComponent) == ["meeting.m4a"])
    }

    @Test("a file still growing is withheld until it stops")
    func growingFileIsWithheld() async throws {
        let folder = try TempFolder()
        let watcher = FolderWatcher(directory: folder.url)

        try folder.write("meeting.m4a", bytes: 512)
        _ = await watcher.poll()

        try folder.write("meeting.m4a", bytes: 4096)  // still copying
        #expect(await watcher.poll().isEmpty)

        #expect(await watcher.poll().map(\.url.lastPathComponent) == ["meeting.m4a"])
    }

    @Test("a settled file keeps being reported, so the ledger is what prevents repeats")
    func watcherDoesNotDeduplicate() async throws {
        let folder = try TempFolder()
        let watcher = FolderWatcher(directory: folder.url)
        try folder.write("meeting.m4a")

        _ = await watcher.poll()
        #expect(await watcher.poll().count == 1)
        #expect(await watcher.poll().count == 1)
    }

    @Test("resetting makes the next poll start the settle check over")
    func resetRestartsSettling() async throws {
        let folder = try TempFolder()
        let watcher = FolderWatcher(directory: folder.url)
        try folder.write("meeting.m4a")

        _ = await watcher.poll()
        #expect(await watcher.poll().count == 1)

        await watcher.reset()
        #expect(await watcher.poll().isEmpty)
    }
}
