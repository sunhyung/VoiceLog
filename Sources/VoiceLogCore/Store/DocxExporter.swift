import Foundation

/// Writes a transcript as a Word document.
///
/// A `.docx` is a ZIP of XML parts, so this is built rather than rendered: three small parts,
/// no styles part, and all formatting applied directly to each run. Direct formatting keeps the
/// package to the minimum Word will open, and avoids a styles part whose names would have to
/// stay in step with the ones referenced here.
public enum DocxExporter {

    /// Half-points, the unit Word measures font size in — `w:sz` of 24 is 12pt body text.
    private enum Size {
        static let title = 36
        static let subtitle = 20
        static let speaker = 22
        static let body = 24
        static let noteHeading = 26
    }

    public static func export(
        _ recording: Recording,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> Data {
        var archive = ZIPArchive(modified: recording.createdAt)
        archive.addFile(path: "[Content_Types].xml", text: contentTypes)
        archive.addFile(path: "_rels/.rels", text: relationships)
        archive.addFile(
            path: "word/document.xml",
            text: document(recording, locale: locale, timeZone: timeZone))
        return archive.data()
    }

    // MARK: - Package parts

    private static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" \
        ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Override PartName="/word/document.xml" \
        ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
        </Types>
        """

    private static let relationships = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" \
        Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" \
        Target="word/document.xml"/>\
        </Relationships>
        """

    // MARK: - Document body

    static func document(_ recording: Recording, locale: Locale, timeZone: TimeZone) -> String {
        var body = ""

        body += paragraph(recording.title, size: Size.title, bold: true)
        body += paragraph(
            subtitle(recording, locale: locale, timeZone: timeZone),
            size: Size.subtitle, italic: true, color: "666666")

        if recording.segments.isEmpty {
            body += paragraph(L10n.tr("전사된 내용이 없습니다."), size: Size.body, italic: true)
        }

        for segment in recording.segments {
            // Speaker and timecode on their own line, greyed: the transcript reads as dialogue,
            // and a reader scanning for who said what should not have to parse each paragraph.
            let name = recording.displayName(forSpeakerID: segment.speakerID)
            body += paragraph(
                "\(name) · \(TranscriptExporter.clockTimecode(segment.range.start))",
                size: Size.speaker, bold: true, color: "555555", spacingBefore: 160)
            body += paragraph(segment.text, size: Size.body)
        }

        for note in recording.notes ?? [] {
            body += paragraph(
                note.promptTitle, size: Size.noteHeading, bold: true, spacingBefore: 320)
            // A model answer is markdown-ish text; each line becomes its own paragraph so line
            // breaks survive rather than collapsing into one block.
            for line in note.text.split(separator: "\n", omittingEmptySubsequences: false) {
                body += paragraph(String(line), size: Size.body)
            }
        }

        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:document \
            xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">\
            <w:body>\(body)<w:sectPr/></w:body></w:document>
            """
    }

    private static func subtitle(
        _ recording: Recording, locale: Locale, timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .short

        var parts = [formatter.string(from: recording.createdAt)]
        parts.append(TranscriptExporter.clockTimecode(recording.duration))
        if let filename = recording.importedFilename {
            parts.append(filename)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Runs

    private static func paragraph(
        _ text: String,
        size: Int,
        bold: Bool = false,
        italic: Bool = false,
        color: String? = nil,
        spacingBefore: Int = 0
    ) -> String {
        var properties = ""
        if spacingBefore > 0 {
            properties += "<w:pPr><w:spacing w:before=\"\(spacingBefore)\"/></w:pPr>"
        }

        var runProperties = ""
        if bold { runProperties += "<w:b/>" }
        if italic { runProperties += "<w:i/>" }
        if let color { runProperties += "<w:color w:val=\"\(color)\"/>" }
        runProperties += "<w:sz w:val=\"\(size)\"/>"

        // `xml:space="preserve"` keeps leading and trailing spaces, which Word would otherwise
        // strip — and which matter in a transcript where spacing came from the recognizer.
        return """
            <w:p>\(properties)<w:r><w:rPr>\(runProperties)</w:rPr>\
            <w:t xml:space="preserve">\(escape(text))</w:t></w:r></w:p>
            """
    }

    /// Escapes the five characters that would otherwise end the text node early.
    ///
    /// Ampersand first: escaping it after the others would double-escape the entities they
    /// produce, turning `<` into `&amp;lt;` and showing the reader raw markup.
    static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
