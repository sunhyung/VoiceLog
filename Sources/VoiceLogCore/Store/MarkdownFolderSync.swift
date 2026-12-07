import Foundation

/// Synchronizes recordings as clean, self-contained Markdown files in a user-chosen local
/// folder (e.g., an Obsidian vault subfolder, iCloud Drive, or Git-tracked notes repo).
///
/// Tracks `Recording.ID -> filename` in `.voicelog-sync-index.json` inside the target folder so
/// re-syncing after editing speakers, adding memos, or generating AI notes updates the exact
/// same file in place instead of spawning duplicate files.
public enum MarkdownFolderSync {

    private static let indexFilename = ".voicelog-sync-index.json"

    private static let datePrefixFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Renders a complete Markdown document for `recording` with YAML frontmatter, personal
    /// memo, bookmarks, chapters, AI notes, and full transcript.
    public static func render(_ recording: Recording) -> String {
        var lines: [String] = ["---"]
        lines.append("voicelog_id: \"\(recording.id.uuidString)\"")
        lines.append("title: \"\(escapeYAML(recording.title))\"")
        lines.append("date: \(ISO8601DateFormatter().string(from: recording.createdAt))")
        lines.append("duration: \(MarkdownExporter.timecode(recording.duration))")
        if recording.pinned {
            lines.append("pinned: true")
        }
        if !recording.tagList.isEmpty {
            lines.append("tags:")
            for tag in recording.tagList {
                lines.append("  - \"\(escapeYAML(tag))\"")
            }
        }
        if !recording.speakers.isEmpty {
            lines.append("speakers:")
            for speaker in recording.speakers {
                lines.append("  - \"\(escapeYAML(speaker.displayName))\"")
            }
        }
        lines.append("---")
        lines.append("")
        lines.append("# \(recording.title)")
        lines.append("")

        if recording.hasUserMemo {
            lines.append("## \(L10n.tr("내 메모"))")
            lines.append("")
            lines.append(recording.trimmedUserMemo)
            lines.append("")
        }

        if !recording.bookmarkList.isEmpty {
            lines.append("## \(L10n.tr("북마크"))")
            lines.append("")
            for bm in recording.bookmarkList {
                let tc = MarkdownExporter.timecode(bm.time)
                if let note = bm.note {
                    lines.append("- **[\(tc)]** \(note)")
                } else {
                    lines.append("- **[\(tc)]**")
                }
            }
            lines.append("")
        }

        if !recording.chapterList.isEmpty {
            lines.append("## \(L10n.tr("챕터 목차"))")
            lines.append("")
            for ch in recording.chapterList {
                lines.append("- **[\(MarkdownExporter.timecode(ch.startTime))]** \(ch.title)")
            }
            lines.append("")
        }

        for note in recording.notes ?? [] {
            lines.append("## \(note.promptTitle)")
            lines.append("")
            lines.append(note.text)
            lines.append("")
        }

        lines.append("## \(L10n.tr("전사문"))")
        lines.append("")
        if recording.segments.isEmpty {
            lines.append("_\(L10n.tr("전사된 내용이 없습니다."))_")
        } else {
            for segment in recording.segments {
                let speaker = recording.displayName(forSpeakerID: segment.speakerID)
                let tc = MarkdownExporter.timecode(segment.range.start)
                lines.append("**\(speaker)** · `\(tc)`")
                lines.append("")
                lines.append(segment.text)
                lines.append("")
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// Writes or updates a single recording inside `folder`.
    @discardableResult
    public static func sync(
        _ recording: Recording,
        to folder: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        var index = loadIndex(in: folder, fileManager: fileManager)
        let idKey = recording.id.uuidString
        let desiredFilename = preferredFilename(for: recording)

        let targetFilename: String
        if let existing = index[idKey] {
            if existing == desiredFilename {
                targetFilename = existing
            } else {
                // Title changed: move to the fresh non-colliding filename and remove the stale one.
                let fresh = uniqueFilename(
                    desired: desiredFilename, excludingOwner: idKey, in: folder, index: index,
                    fileManager: fileManager)
                let oldURL = folder.appendingPathComponent(existing)
                try? fileManager.removeItem(at: oldURL)
                targetFilename = fresh
            }
        } else {
            targetFilename = uniqueFilename(
                desired: desiredFilename, excludingOwner: idKey, in: folder, index: index,
                fileManager: fileManager)
        }

        let destination = folder.appendingPathComponent(targetFilename)
        try render(recording).write(to: destination, atomically: true, encoding: .utf8)

        index[idKey] = targetFilename
        try saveIndex(index, in: folder)
        return destination
    }

    /// Syncs all recordings in `recordings` to `folder` and returns the count written.
    @discardableResult
    public static func syncAll(
        _ recordings: [Recording],
        to folder: URL,
        fileManager: FileManager = .default
    ) throws -> Int {
        var count = 0
        for recording in recordings {
            _ = try sync(recording, to: folder, fileManager: fileManager)
            count += 1
        }
        return count
    }

    // MARK: - Private

    static func preferredFilename(for recording: Recording) -> String {
        let prefix = datePrefixFormatter.string(from: recording.createdAt)
        let forbidden: Set<Character> = ["/", ":", "\\", "*", "?", "\"", "<", ">", "|"]
        var cleaned = String(recording.title.map { forbidden.contains($0) ? "-" : $0 })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "VoiceLog" }
        return "\(prefix) \(String(cleaned.prefix(55))).md"
    }

    private static func uniqueFilename(
        desired: String,
        excludingOwner idKey: String,
        in folder: URL,
        index: [String: String],
        fileManager: FileManager
    ) -> String {
        let usedByOthers = Set(index.filter { $0.key != idKey }.values)
        func isAvailable(_ candidate: String) -> Bool {
            if usedByOthers.contains(candidate) { return false }
            let path = folder.appendingPathComponent(candidate).path
            return !fileManager.fileExists(atPath: path)
        }
        if isAvailable(desired) { return desired }
        let stem = (desired as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = "\(stem) \(n).md"
            if isAvailable(candidate) { return candidate }
            n += 1
        }
    }

    private static func loadIndex(in folder: URL, fileManager: FileManager) -> [String: String] {
        let url = folder.appendingPathComponent(indexFilename)
        guard fileManager.fileExists(atPath: url.path),
            let data = try? Data(contentsOf: url),
            let decoded = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return decoded
    }

    private static func saveIndex(_ index: [String: String], in folder: URL) throws {
        let url = folder.appendingPathComponent(indexFilename)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(index)
        try data.write(to: url, options: .atomic)
    }

    private static func escapeYAML(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
