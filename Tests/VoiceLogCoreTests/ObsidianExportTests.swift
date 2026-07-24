import Foundation
import Testing

@testable import VoiceLogCore

/// A throwaway directory standing in for a vault.
private final class TempVault {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogVault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

private func vaultFixture(
    title: String = "주간 회의",
    speakers: [String] = ["김철수", "Alice"],
    texts: [String] = ["안녕하세요", "Nice to meet you"],
    importedFilename: String? = nil,
    notes: [IntelligenceNote] = []
) -> Recording {
    let roster = speakers.enumerated().map { index, name in
        Speaker(
            id: "s\(index)", displayName: name,
            track: index == 0 ? .microphone : .system, colorIndex: index)
    }
    return Recording(
        title: title,
        createdAt: Date(timeIntervalSince1970: 1_784_818_800),
        duration: 1812.5,
        localeIdentifier: "ko-KR",
        importedFilename: importedFilename,
        speakers: roster,
        segments: texts.enumerated().map { index, text in
            TranscriptSegment(
                track: index % 2 == 0 ? .microphone : .system,
                speakerID: "s\(index % max(1, roster.count))",
                range: TimeRange(start: Double(index) * 65, end: Double(index) * 65 + 60),
                text: text, isFinal: true)
        },
        notes: notes.isEmpty ? nil : notes)
}

// MARK: - Frontmatter

@Suite("Obsidian frontmatter")
struct ObsidianFrontmatterTests {

    private func frontmatter(_ recording: Recording) -> [String] {
        let note = ObsidianExporter.note(for: recording)
        let parts = note.components(separatedBy: "---")
        // The note opens with "---", so the block sits in parts[1].
        return parts.count > 1 ? parts[1].split(separator: "\n").map(String.init) : []
    }

    @Test("the note opens with a frontmatter block Obsidian can read")
    func hasFrontmatter() {
        let note = ObsidianExporter.note(for: vaultFixture())

        #expect(note.hasPrefix("---\n"))
        #expect(note.contains("\n---\n"))
    }

    @Test("title, date, duration and tags are recorded as properties")
    func carriesProperties() {
        let lines = frontmatter(vaultFixture())

        #expect(lines.contains { $0.hasPrefix("title:") })
        #expect(lines.contains { $0.hasPrefix("duration: 30:12") })
        #expect(lines.contains { $0.contains("voicelog") })
        // ISO-8601 is what Obsidian parses as a date property.
        #expect(lines.contains { $0.hasPrefix("date: 2026-") && $0.contains("T") })
    }

    @Test("speakers become wiki links, so each becomes a note with back-links")
    func speakersAreWikiLinks() {
        let lines = frontmatter(vaultFixture())

        #expect(lines.contains { $0.contains("[[김철수]]") })
        #expect(lines.contains { $0.contains("[[Alice]]") })
    }

    @Test("an imported recording records where it came from")
    func recordsSource() {
        let lines = frontmatter(vaultFixture(importedFilename: "interview.m4a"))

        #expect(lines.contains { $0.hasPrefix("source:") && $0.contains("interview.m4a") })
    }

    @Test("a title with a colon is quoted, or the rest of the frontmatter is lost")
    func quotesColonTitles() {
        let lines = frontmatter(vaultFixture(title: "Q3: 예산 회의"))

        // Unquoted, `title: Q3: 예산` is invalid YAML, and a recovering parser drops the
        // remaining properties — date, speakers and tags all disappear with it.
        #expect(lines.contains { $0 == "title: \"Q3: 예산 회의\"" })
        #expect(lines.contains { $0.hasPrefix("date:") })
    }

    @Test("a quote inside the title is escaped rather than ending the value early")
    func escapesQuotes() {
        #expect(ObsidianExporter.yamlScalar("그가 \"좋다\"고 함") == "\"그가 \\\"좋다\\\"고 함\"")
    }

    @Test("plain values are left unquoted")
    func plainValuesUnquoted() {
        #expect(ObsidianExporter.yamlScalar("주간 회의") == "주간 회의")
    }
}

// MARK: - Body

@Suite("Obsidian note body")
struct ObsidianBodyTests {

    @Test("each segment is attributed with a wiki link and a timecode")
    func bodyAttribution() {
        let note = ObsidianExporter.note(for: vaultFixture())

        #expect(note.contains("**[[김철수]]** · 00:00"))
        #expect(note.contains("안녕하세요"))
    }

    @Test("saved AI notes follow the transcript as their own sections")
    func includesNotes() {
        let summary = IntelligenceNote(
            promptTitle: "회의 요약", text: "배포는 화요일.", model: "claude-opus-4-8")
        let note = ObsidianExporter.note(for: vaultFixture(notes: [summary]))

        #expect(note.contains("## 회의 요약"))
        #expect(note.contains("배포는 화요일."))
    }

    @Test("a speaker name containing link syntax cannot break out of the brackets")
    func sanitisesLinkTargets() {
        let note = ObsidianExporter.note(for: vaultFixture(speakers: ["김[철]수|팀장", "B"]))

        #expect(note.contains("[[김철수-팀장]]"))
        #expect(!note.contains("[[김[철]수"))
    }

    @Test("an empty transcript still produces a valid note")
    func emptyTranscript() {
        let empty = Recording(title: "빈 녹음", localeIdentifier: "ko-KR")
        let note = ObsidianExporter.note(for: empty)

        #expect(note.hasPrefix("---\n"))
        #expect(note.contains("전사된 내용이 없습니다"))
    }
}

// MARK: - Filenames

@Suite("Obsidian filenames")
struct ObsidianFilenameTests {

    @Test("the note is named after the meeting")
    func namedAfterTitle() {
        #expect(ObsidianExporter.filename(for: vaultFixture()) == "주간 회의.md")
    }

    @Test("characters that would escape the folder or break links are replaced")
    func sanitisesForbidden() {
        let name = ObsidianExporter.filename(for: vaultFixture(title: "2026/07 회의: 배포 #1"))

        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(!name.contains("#"))
        #expect(name.hasSuffix(".md"))
    }

    @Test("a title that is only forbidden characters still yields a usable name")
    func degradesGracefully() {
        #expect(ObsidianExporter.filename(for: vaultFixture(title: "///")) == "---.md")
        #expect(ObsidianExporter.filename(for: vaultFixture(title: "###")) == "transcript.md")
        #expect(ObsidianExporter.filename(for: vaultFixture(title: "   ")) == "transcript.md")
    }

    @Test("a leading dot is stripped, since it would hide the note")
    func stripsLeadingDot() {
        #expect(ObsidianExporter.filename(for: vaultFixture(title: ".hidden")) == "hidden.md")
    }

    @Test("a very long title is truncated to stay within the filesystem limit")
    func truncatesLongTitles() {
        let long = String(repeating: "회", count: 300)
        let name = ObsidianExporter.filename(for: vaultFixture(title: long))

        #expect(name.utf8.count < 255)
        #expect(name.hasSuffix(".md"))
    }
}

// MARK: - Writing into a vault

@Suite("Obsidian vault writing")
struct ObsidianWriteTests {

    @Test("the note lands in the vault and contains the transcript")
    func writesIntoVault() throws {
        let vault = try TempVault()

        let written = try ObsidianExporter.write(vaultFixture(), toVault: vault.url)

        #expect(written.lastPathComponent == "주간 회의.md")
        let contents = try String(contentsOf: written, encoding: .utf8)
        #expect(contents.contains("안녕하세요"))
        #expect(contents.hasPrefix("---\n"))
    }

    @Test("a second meeting with the same title does not overwrite the first")
    func doesNotOverwrite() throws {
        let vault = try TempVault()

        let first = try ObsidianExporter.write(vaultFixture(texts: ["첫 회의"]), toVault: vault.url)
        let second = try ObsidianExporter.write(
            vaultFixture(texts: ["둘째 회의"]), toVault: vault.url)

        #expect(first.lastPathComponent == "주간 회의.md")
        #expect(second.lastPathComponent == "주간 회의 2.md")
        // The first note must still say what it originally said.
        #expect(try String(contentsOf: first, encoding: .utf8).contains("첫 회의"))
        #expect(try String(contentsOf: second, encoding: .utf8).contains("둘째 회의"))
    }

    @Test("a vault folder that is gone is reported rather than silently skipped")
    func missingVaultIsReported() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogNoVault-\(UUID().uuidString)")

        #expect(throws: ObsidianExporter.ExportError.vaultUnreachable(missing.path)) {
            try ObsidianExporter.write(vaultFixture(), toVault: missing)
        }
    }

    @Test("a file where the vault should be is refused, not written into")
    func fileInsteadOfFolder() throws {
        let vault = try TempVault()
        let file = vault.url.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: file)

        #expect(throws: ObsidianExporter.ExportError.vaultUnreachable(file.path)) {
            try ObsidianExporter.write(vaultFixture(), toVault: file)
        }
    }
}
