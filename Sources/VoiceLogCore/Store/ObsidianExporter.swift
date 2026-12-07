import Foundation

/// Writes a transcript into an Obsidian vault as a note.
///
/// Distinct from `MarkdownExporter`, which produces text to paste somewhere. A vault note has
/// to be *useful inside Obsidian*: YAML frontmatter so the recording shows up in property
/// queries and Dataview tables, and `[[wiki links]]` for speakers so every person becomes a
/// note that back-links to every meeting they attended. Pasted markdown gives none of that.
///
/// Writing straight into the vault folder rather than through a save panel is the point — a
/// note that needs a file dialog every time is not an integration, it is an export.
public enum ObsidianExporter {

    public enum ExportError: LocalizedError, Equatable {
        case vaultUnreachable(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .vaultUnreachable(let path):
                return L10n.tr("Obsidian 볼트 폴더를 찾을 수 없습니다: %@", path)
            case .writeFailed(let reason):
                return L10n.tr("노트를 저장하지 못했습니다: %@", reason)
            }
        }
    }

    /// Renders the note, frontmatter included.
    public static func note(
        for recording: Recording,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var lines = ["---"]
        lines.append("title: \(yamlScalar(recording.title))")
        lines.append("date: \(iso8601String(recording.createdAt))")
        lines.append("duration: \(MarkdownExporter.timecode(recording.duration))")

        if !recording.speakers.isEmpty {
            lines.append("speakers:")
            for speaker in recording.speakers {
                // A YAML list of wiki links, so each speaker resolves to their own note and
                // accumulates back-links from every meeting they appear in.
                lines.append("  - \"[[\(sanitizeLinkTarget(speaker.displayName))]]\"")
            }
        }
        if let source = recording.importedFilename {
            lines.append("source: \(yamlScalar(source))")
        }
        lines.append("tags:")
        lines.append("  - voicelog")
        lines.append("  - transcript")
        var emittedTags: Set<String> = ["voicelog", "transcript"]
        for tag in recording.tagList {
            let obsidianTag = tag
                .replacingOccurrences(of: " ", with: "-")
                .replacingOccurrences(of: "#", with: "")
            let key = obsidianTag.lowercased()
            guard !obsidianTag.isEmpty, emittedTags.insert(key).inserted else { continue }
            lines.append("  - \(yamlScalar(obsidianTag))")
        }
        lines.append("---")
        lines.append("")

        if recording.segments.isEmpty {
            lines.append("_\(L10n.tr("전사된 내용이 없습니다."))_")
        } else {
            for segment in recording.segments {
                let name = sanitizeLinkTarget(
                    recording.displayName(forSpeakerID: segment.speakerID))
                let time = MarkdownExporter.timecode(segment.range.start)
                lines.append("**[[\(name)]]** · \(time)")
                lines.append("")
                lines.append(segment.text)
                lines.append("")
            }
        }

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

        for note in recording.notes ?? [] {
            lines.append("## \(note.promptTitle)")
            lines.append("")
            lines.append(note.text)
            lines.append("")
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// Writes the note into `vault` and returns where it landed.
    public static func write(
        _ recording: Recording,
        toVault vault: URL,
        locale: Locale = .current,
        timeZone: TimeZone = .current,
        fileManager: FileManager = .default
    ) throws -> URL {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: vault.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw ExportError.vaultUnreachable(vault.path)
        }

        let destination = uniqueURL(
            for: filename(for: recording), in: vault, fileManager: fileManager)
        do {
            try note(for: recording, locale: locale, timeZone: timeZone)
                .write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
        return destination
    }

    // MARK: - Naming

    /// Characters that cannot appear in a note's filename.
    ///
    /// `/` and `:` would be read as path separators; the rest are what Obsidian itself refuses
    /// because they collide with link syntax. Replacing rather than stripping keeps the title
    /// readable — a meeting called "Q3: 예산" should not silently become "Q3 예산".
    private static let forbidden: [Character: String] = [
        "/": "-", ":": "-", "\\": "-", "#": "", "^": "", "[": "(", "]": ")",
        "|": "-", "?": "", "*": "", "\"": "'", "<": "(", ">": ")",
    ]

    static func filename(for recording: Recording) -> String {
        var name = ""
        for character in recording.title {
            name.append(forbidden[character] ?? String(character))
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot would hide the note from Obsidian and the Finder alike.
        while name.hasPrefix(".") { name.removeFirst() }

        let base = name.isEmpty ? "transcript" : name
        // 60 characters keeps the name inside the 255-byte filesystem limit even when every
        // character is three-byte Hangul, with room for an extension and a numeric suffix.
        return String(base.prefix(60)) + ".md"
    }

    /// Appends ` 2`, ` 3`… when a note of that name already exists.
    ///
    /// Overwriting would be the worse failure: two meetings can legitimately share a title,
    /// and silently replacing yesterday's notes is not something the user could undo.
    static func uniqueURL(
        for filename: String, in directory: URL, fileManager: FileManager = .default
    ) -> URL {
        let stem = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension

        var candidate = directory.appendingPathComponent(filename)
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(stem) \(counter).\(ext)")
            counter += 1
        }
        return candidate
    }

    // MARK: - YAML

    /// Quotes a frontmatter value when it would otherwise change the document's meaning.
    ///
    /// A title containing a colon is the common case — `title: Q3: 예산` is invalid YAML, and a
    /// parser recovering from it silently drops the rest of the frontmatter, taking the date,
    /// speakers and tags with it.
    static func yamlScalar(_ value: String) -> String {
        let needsQuoting =
            value.isEmpty
            || value.contains(where: { ":#[]{}&*!|>%@`\"'".contains($0) })
            || value.first == " " || value.last == " "
        guard needsQuoting else { return value }

        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// Strips the characters that would break out of `[[…]]`.
    static func sanitizeLinkTarget(_ name: String) -> String {
        name.replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "|", with: "-")
            .replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Built per call rather than shared: `ISO8601DateFormatter` is a mutable class, so a
    /// static instance is a data race waiting for two exports on different threads.
    static func iso8601String(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
