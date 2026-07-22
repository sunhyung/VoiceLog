import Foundation
import UniformTypeIdentifiers

/// A file sitting in a watched folder, as one scan saw it.
public struct WatchedFile: Hashable, Sendable {
    public let url: URL
    public let size: Int64
    public let modifiedAt: Date

    public init(url: URL, size: Int64, modifiedAt: Date) {
        self.url = url
        self.size = size
        self.modifiedAt = modifiedAt
    }

    /// Identifies a particular file *with particular contents*.
    ///
    /// Path alone is not enough: someone who re-exports over the same name expects the new
    /// version transcribed. Contents alone is not enough either, because two copies of the
    /// same recording in the folder are two things the user put there deliberately.
    ///
    /// The timestamp is truncated to whole seconds because file systems and network volumes
    /// disagree about sub-second precision, and a fingerprint that drifted would re-import the
    /// same file forever.
    public var fingerprint: String {
        "\(url.standardizedFileURL.path)|\(size)|\(Int(modifiedAt.timeIntervalSince1970))"
    }
}

/// Remembers which files have already been imported.
///
/// Persisted, because the alternative is re-transcribing the entire watch folder every time
/// the app launches — hours of compute and a library full of duplicates.
public struct ImportLedger: Codable, Sendable, Equatable {

    /// Bounded so a long-lived watch folder cannot grow the ledger without limit. Oldest
    /// entries fall off; re-importing a file from a year ago is a far smaller problem than a
    /// preferences file that grows forever.
    public static let capacity = 5000

    private var order: [String]

    public init() {
        order = []
    }

    public func contains(_ file: WatchedFile) -> Bool {
        order.contains(file.fingerprint)
    }

    public mutating func record(_ file: WatchedFile) {
        let fingerprint = file.fingerprint
        guard !order.contains(fingerprint) else { return }
        order.append(fingerprint)
        if order.count > Self.capacity {
            order.removeFirst(order.count - Self.capacity)
        }
    }

    /// The subset of `files` that has not been imported yet, in the order given.
    ///
    /// Order is preserved because a batch of files dropped together should land in the library
    /// the way they were recorded, not shuffled by a set's hashing.
    public func newFiles(among files: [WatchedFile]) -> [WatchedFile] {
        files.filter { !contains($0) }
    }

    public var count: Int { order.count }
}

/// Decides what in a folder is worth importing.
///
/// Separated from the watching itself so the rules — which files count, when a file has
/// finished copying — can be checked without a timer or a file system.
public enum WatchFolderScanner {

    /// Extensions of files that something else is still writing.
    ///
    /// Browsers, cloud clients and copy tools all use a placeholder suffix while a transfer is
    /// in flight. Importing one produces a truncated recording and a confusing failure.
    private static let inProgressExtensions: Set<String> = [
        "download", "crdownload", "part", "partial", "tmp", "temp", "opdownload", "!ut",
    ]

    /// Whether the name looks like something this app can transcribe.
    ///
    /// Extension-based rather than opening each file: a scan runs every few seconds over the
    /// whole folder, and probing every file with AVFoundation would cost more than the import
    /// it is trying to schedule. The real check happens once, just before importing.
    public static func isEligible(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        // Dotfiles are metadata (.DS_Store, ._resource forks), never user recordings.
        guard !name.hasPrefix("."), !name.isEmpty else { return false }

        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, !inProgressExtensions.contains(ext) else { return false }
        guard let type = UTType(filenameExtension: ext) else { return false }

        return MediaImporter.supportedContentTypes.contains { type.conforms(to: $0) }
    }

    /// The files present in both scans at an identical size.
    ///
    /// A file that grew between two scans is still being copied. Waiting for it to hold still
    /// costs one scan interval and avoids transcribing half a download — which would otherwise
    /// look like a recording that simply cuts off, with nothing to indicate why.
    ///
    /// Zero-byte files are never settled: a freshly created placeholder is stable at zero for
    /// as long as the writer takes to produce its first block.
    public static func settled(
        current: [WatchedFile], previous: [WatchedFile]
    ) -> [WatchedFile] {
        let previousSizes = Dictionary(
            previous.map { ($0.url.standardizedFileURL, $0.size) },
            uniquingKeysWith: { _, last in last })
        return current.filter { file in
            file.size > 0 && previousSizes[file.url.standardizedFileURL] == file.size
        }
    }

    /// Lists the eligible files in `directory`, oldest first so a batch imports in the order it
    /// arrived.
    public static func scan(
        _ directory: URL, fileManager: FileManager = .default
    ) -> [WatchedFile] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard
            let entries = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys,
                // Subdirectories are not descended into: a watch folder is a drop box, and
                // recursing risks pulling in an entire music library someone symlinked.
                options: [
                    .skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants,
                ])
        else { return [] }

        return
            entries
            .compactMap { url -> WatchedFile? in
                guard isEligible(url),
                    let values = try? url.resourceValues(forKeys: Set(keys)),
                    values.isRegularFile == true,
                    let size = values.fileSize,
                    let modified = values.contentModificationDate
                else { return nil }
                return WatchedFile(url: url, size: Int64(size), modifiedAt: modified)
            }
            .sorted { $0.modifiedAt < $1.modifiedAt }
    }
}
