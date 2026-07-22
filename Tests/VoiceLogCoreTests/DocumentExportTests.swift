import Foundation
import Testing

@testable import VoiceLogCore

private func documentFixture(
    title: String = "주간 회의",
    speaker: String = "김철수",
    texts: [String] = ["안녕하세요", "배포 일정을 확인했습니다"],
    notes: [IntelligenceNote] = []
) -> Recording {
    Recording(
        title: title,
        createdAt: Date(timeIntervalSince1970: 1_770_000_000),
        duration: 125,
        localeIdentifier: "ko-KR",
        speakers: [Speaker(id: "mic-1", displayName: speaker, track: .microphone, colorIndex: 0)],
        segments: texts.enumerated().map { index, text in
            TranscriptSegment(
                track: .microphone, speakerID: "mic-1",
                range: TimeRange(start: Double(index) * 65, end: Double(index) * 65 + 60),
                text: text, isFinal: true)
        },
        notes: notes.isEmpty ? nil : notes)
}

// MARK: - ZIP

@Suite("ZIPArchive")
struct ZIPArchiveTests {

    private func archive(_ files: [(String, String)]) -> Data {
        var zip = ZIPArchive(modified: Date(timeIntervalSince1970: 1_770_000_000))
        for (path, text) in files { zip.addFile(path: path, text: text) }
        return zip.data()
    }

    /// Little-endian read, matching how ZIP stores every integer.
    private func uint32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }

    private func uint16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    @Test("the archive opens with a local file header signature")
    func startsWithLocalHeader() {
        let data = archive([("a.txt", "hello")])

        #expect(uint32(data, at: 0) == 0x0403_4B50)
    }

    @Test("the archive ends with an end-of-central-directory record naming every entry")
    func endsWithEOCD() {
        let data = archive([("a.txt", "hello"), ("b/c.xml", "<x/>")])
        let eocd = data.count - 22

        #expect(uint32(data, at: eocd) == 0x0605_4B50)
        #expect(uint16(data, at: eocd + 8) == 2)  // entries on this disk
        #expect(uint16(data, at: eocd + 10) == 2)  // entries in total
    }

    @Test("the central directory offset in the trailer points at a central directory record")
    func centralDirectoryOffsetIsCorrect() {
        let data = archive([("a.txt", "hello")])
        let eocd = data.count - 22
        let offset = Int(uint32(data, at: eocd + 16))

        #expect(uint32(data, at: offset) == 0x0201_4B50)
    }

    @Test("stored entries record the payload size unchanged in both size fields")
    func storedSizesMatch() {
        let payload = "hello"
        let data = archive([("a.txt", payload)])

        #expect(uint32(data, at: 18) == UInt32(payload.utf8.count))  // compressed
        #expect(uint32(data, at: 22) == UInt32(payload.utf8.count))  // uncompressed
    }

    @Test("CRC-32 matches the published check value, so readers will not reject entries")
    func crc32IsCorrect() {
        // The standard IEEE CRC-32 check value for "123456789".
        #expect(ZIPArchive.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(ZIPArchive.crc32(Data()) == 0)
    }

    @Test("names are flagged as UTF-8, so a Korean filename survives the round trip")
    func namesAreFlaggedUTF8() {
        let data = archive([("문서.xml", "x")])

        // General purpose bit 11 marks UTF-8 names.
        #expect(uint16(data, at: 6) == 0x0800)
    }

    @Test("a date is encoded in the MS-DOS form ZIP requires")
    func dosTimestampEncoding() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(
            from: DateComponents(year: 2026, month: 7, day: 22, hour: 14, minute: 30, second: 20))!

        let (time, day) = ZIPArchive.dosTimestamp(date)

        #expect(day == UInt16(46) << 9 | UInt16(7) << 5 | UInt16(22))
        #expect(time == UInt16(14) << 11 | UInt16(30) << 5 | UInt16(10))
    }

    @Test("a date before the 1980 epoch is clamped, not wrapped into a future year")
    func preEpochDateIsClamped() {
        let (_, day) = ZIPArchive.dosTimestamp(Date(timeIntervalSince1970: 0))  // 1970

        #expect(day >> 9 == 0)  // year 1980
    }

    @Test("the same input produces the same bytes, so output is reproducible")
    func outputIsDeterministic() {
        #expect(archive([("a.txt", "hello")]) == archive([("a.txt", "hello")]))
    }

    @Test("an empty archive is still a valid one")
    func emptyArchive() {
        let data = archive([])

        #expect(data.count == 22)
        #expect(uint32(data, at: 0) == 0x0605_4B50)
    }
}

// MARK: - DOCX

@Suite("DocxExporter")
struct DocxExporterTests {

    private func documentXML(_ recording: Recording) -> String {
        DocxExporter.document(recording, locale: Locale(identifier: "ko_KR"), timeZone: .gmt)
    }

    @Test("the package contains exactly the three parts Word needs")
    func packageHasRequiredParts() {
        let data = DocxExporter.export(documentFixture())
        let text = String(decoding: data, as: UTF8.self)

        // Stored entries keep names in the clear, so they are findable in the raw bytes.
        #expect(text.contains("[Content_Types].xml"))
        #expect(text.contains("_rels/.rels"))
        #expect(text.contains("word/document.xml"))
    }

    @Test("the document declares the WordprocessingML namespace and a body")
    func documentIsWellFormedWordML() {
        let xml = documentXML(documentFixture())

        #expect(xml.contains("xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml"))
        #expect(xml.contains("<w:body>"))
        #expect(xml.contains("</w:document>"))
    }

    @Test("the produced XML actually parses")
    func documentParsesAsXML() {
        let xml = documentXML(documentFixture(texts: ["a < b & c > d", "따옴표 \"인용\""]))

        // XMLDocument rejects anything malformed, which is the failure this guards against.
        #expect(throws: Never.self) {
            try XMLDocument(data: Data(xml.utf8), options: [])
        }
    }

    @Test("title, speaker and every segment reach the document")
    func contentIsPresent() {
        let xml = documentXML(documentFixture())

        #expect(xml.contains("주간 회의"))
        #expect(xml.contains("김철수"))
        #expect(xml.contains("안녕하세요"))
        #expect(xml.contains("배포 일정을 확인했습니다"))
    }

    @Test("markup characters in the transcript are escaped rather than breaking the file")
    func escapesMarkup() {
        let xml = documentXML(documentFixture(texts: ["a < b & c > d"]))

        #expect(xml.contains("a &lt; b &amp; c &gt; d"))
        #expect(!xml.contains("a < b & c > d"))
    }

    @Test("an ampersand is not escaped twice")
    func noDoubleEscaping() {
        #expect(DocxExporter.escape("<") == "&lt;")
        #expect(DocxExporter.escape("&") == "&amp;")
        #expect(!DocxExporter.escape("<").contains("&amp;lt;"))
    }

    @Test("spacing inside a segment is preserved rather than collapsed by Word")
    func preservesSpace() {
        let xml = documentXML(documentFixture())

        #expect(xml.contains("xml:space=\"preserve\""))
    }

    @Test("saved notes are appended after the transcript")
    func includesNotes() {
        let note = IntelligenceNote(
            promptTitle: "회의 요약", text: "첫 줄\n둘째 줄", model: "claude-opus-4-8")
        let xml = documentXML(documentFixture(notes: [note]))

        #expect(xml.contains("회의 요약"))
        #expect(xml.contains("첫 줄"))
        // Each line of a note becomes its own paragraph, so line breaks survive.
        #expect(xml.contains("둘째 줄"))
    }

    @Test("a transcript with no segments still produces a valid document that says so")
    func emptyTranscript() {
        let empty = Recording(title: "빈 녹음", localeIdentifier: "ko-KR")
        let xml = DocxExporter.document(empty, locale: .current, timeZone: .gmt)

        #expect(xml.contains("전사된 내용이 없습니다"))
        #expect(throws: Never.self) { try XMLDocument(data: Data(xml.utf8), options: []) }
    }
}

// MARK: - PDF

@Suite("PDFExporter")
struct PDFExporterTests {

    @Test("the output carries the PDF signature and an end-of-file marker")
    func producesRealPDF() {
        let data = PDFExporter.export(documentFixture())

        #expect(data.count > 500)
        #expect(data.prefix(5) == Data("%PDF-".utf8))
        #expect(String(decoding: data.suffix(32), as: UTF8.self).contains("%%EOF"))
    }

    @Test("the laid-out text contains the transcript, its speakers and its title")
    func attributedContentIsComplete() {
        let text = PDFExporter.attributedTranscript(
            documentFixture(), locale: Locale(identifier: "ko_KR"), timeZone: .gmt
        ).string

        #expect(text.contains("주간 회의"))
        #expect(text.contains("김철수"))
        #expect(text.contains("안녕하세요"))
        #expect(text.contains("배포 일정을 확인했습니다"))
    }

    @Test("timecodes are included so a reader can find the moment in the audio")
    func includesTimecodes() {
        let text = PDFExporter.attributedTranscript(
            documentFixture(), locale: .current, timeZone: .gmt
        ).string

        #expect(text.contains("00:00"))
        #expect(text.contains("01:05"))
    }

    @Test("a long meeting produces more than one page rather than one clipped one")
    func paginatesLongTranscripts() {
        let long = documentFixture(
            texts: (1...400).map { "\($0)번째 발언입니다. 회의 내용이 이어집니다." })
        let data = PDFExporter.export(long)

        // Each page is its own object; counting them is how the page count shows up in bytes.
        let pageCount =
            String(decoding: data, as: UTF8.self).components(separatedBy: "/Type /Page").count - 1
        #expect(pageCount > 1)
    }

    @Test("an empty transcript still produces a one-page document")
    func emptyTranscriptStillRenders() {
        let data = PDFExporter.export(Recording(title: "빈 녹음", localeIdentifier: "ko-KR"))

        #expect(data.prefix(5) == Data("%PDF-".utf8))
    }
}

// MARK: - Format metadata

@Suite("DocumentFormat")
struct DocumentFormatTests {

    @Test("each format names its own extension")
    func extensions() {
        #expect(DocumentFormat.pdf.fileExtension == "pdf")
        #expect(DocumentFormat.docx.fileExtension == "docx")
    }

    @Test("the suggested filename carries the document extension, not a text one")
    func suggestedFilenames() {
        let recording = documentFixture(title: "주간 회의")

        #expect(
            TranscriptExporter.suggestedFilename(for: recording, document: .pdf) == "주간 회의.pdf")
        #expect(
            TranscriptExporter.suggestedFilename(for: recording, document: .docx)
                == "주간 회의.docx")
    }

    @Test("a title containing path separators cannot escape the chosen folder")
    func filenameIsSanitised() {
        let recording = documentFixture(title: "2026/07 회의: 배포")
        let name = TranscriptExporter.suggestedFilename(for: recording, document: .pdf)

        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(name.hasSuffix(".pdf"))
    }

    @Test("dispatching by format produces that format's bytes")
    func dataDispatch() {
        let recording = documentFixture()

        #expect(DocumentFormat.pdf.data(for: recording).prefix(5) == Data("%PDF-".utf8))
        // Every ZIP, and therefore every .docx, starts with the local file header signature.
        #expect(DocumentFormat.docx.data(for: recording).prefix(2) == Data("PK".utf8))
    }
}
