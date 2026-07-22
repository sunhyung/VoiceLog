import Foundation

/// Watches one folder and reports files that have finished arriving.
///
/// Polling rather than file-system events. Events react faster, but they are also unreliable
/// on exactly the volumes a watch folder tends to live on — network shares, cloud drives,
/// external disks — and a watch folder that silently stops noticing files is worse than one
/// that reacts a few seconds late. A directory listing every few seconds costs nothing next to
/// the transcription it schedules.
///
/// Holds no ledger of its own. Deciding what has already been imported belongs to whoever owns
/// the library, because that is the only place that knows whether an import actually happened.
public actor FolderWatcher {

    public let directory: URL

    /// What the previous poll saw, used to tell a finished copy from one still in progress.
    private var previous: [WatchedFile] = []

    public init(directory: URL) {
        self.directory = directory
    }

    /// Files that were present at the same size in both this poll and the last one.
    ///
    /// The first poll after starting always returns nothing: with no previous scan to compare
    /// against, every file looks like it might still be copying. Files already in the folder
    /// therefore appear one interval later, which is the right trade — importing a partial
    /// file is a silent, hard-to-diagnose failure, and waiting is merely slow.
    public func poll(fileManager: FileManager = .default) -> [WatchedFile] {
        let current = WatchFolderScanner.scan(directory, fileManager: fileManager)
        defer { previous = current }
        return WatchFolderScanner.settled(current: current, previous: previous)
    }

    /// Forgets what the last poll saw, so the next one starts the settle check again.
    public func reset() {
        previous = []
    }
}
