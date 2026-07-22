import Foundation
import Testing

@testable import VoiceLogCore

private func exportFixture() -> Recording {
    Recording(
        title: "주간 회의",
        createdAt: Date(timeIntervalSince1970: 1_784_818_800),
        duration: 1812.5,
        localeIdentifier: "ko-KR",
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
                range: TimeRange(start: 3661.25, end: 3663.0), text: "반갑습니다", isFinal: true),
        ])
}

@Suite("TranscriptExporter formats")
struct TranscriptExporterTests {

    @Test("every format has a distinct extension and a name")
    func formatsAreDistinct() {
        let extensions = TranscriptFormat.allCases.map(\.fileExtension)
        #expect(Set(extensions).count == extensions.count)
        for format in TranscriptFormat.allCases {
            #expect(!format.displayName.isEmpty)
        }
    }

    @Test("SubRip cues are numbered from one and use comma milliseconds")
    func subRipStructure() {
        let srt = TranscriptExporter.export(exportFixture(), as: .srt)
        let lines = srt.components(separatedBy: "\n")

        #expect(lines[0] == "1")
        #expect(lines[1] == "00:00:12,500 --> 00:00:15,200")
        #expect(lines[2] == "나: 안녕하세요")
        // A blank line between cues is what separates them in the format.
        #expect(lines[3].isEmpty)
        #expect(lines[4] == "2")
    }

    @Test("WebVTT starts with its header and uses dot milliseconds and voice spans")
    func webVTTStructure() {
        let vtt = TranscriptExporter.export(exportFixture(), as: .vtt)

        #expect(vtt.hasPrefix("WEBVTT\n\n"))
        #expect(vtt.contains("00:00:12.500 --> 00:00:15.200"))
        #expect(vtt.contains("<v 나>안녕하세요"))
    }

    @Test("subtitle timecodes pad to hours and carry past an hour correctly")
    func subtitleTimecodes() {
        #expect(TranscriptExporter.subtitleTimecode(0, millisecondSeparator: ",") == "00:00:00,000")
        #expect(
            TranscriptExporter.subtitleTimecode(3661.25, millisecondSeparator: ",")
                == "01:01:01,250")
        #expect(
            TranscriptExporter.subtitleTimecode(59.999, millisecondSeparator: ".") == "00:00:59.999"
        )
    }

    @Test("a negative timecode is clamped rather than rendering a minus sign")
    func negativeTimecodeClamped() {
        #expect(TranscriptExporter.subtitleTimecode(-5, millisecondSeparator: ",") == "00:00:00,000")
    }

    @Test("plain text carries the speaker and timecode for every segment")
    func plainTextStructure() {
        let text = TranscriptExporter.export(exportFixture(), as: .plainText)

        #expect(text.contains("[00:12] 나"))
        #expect(text.contains("안녕하세요"))
        #expect(text.contains("[1:01:01] 참석자 1"))
    }

    @Test("HTML escapes characters that would otherwise break the markup")
    func htmlEscaping() {
        var recording = exportFixture()
        recording.title = "Q&A <스크립트>"
        recording.segments[0].text = "a < b & c > d"

        let html = TranscriptExporter.export(
            recording, as: .html, locale: Locale(identifier: "ko-KR"),
            timeZone: TimeZone(identifier: "UTC")!)

        #expect(html.contains("Q&amp;A &lt;스크립트&gt;"))
        #expect(html.contains("a &lt; b &amp; c &gt; d"))
        #expect(!html.contains("<스크립트>"))
    }

    @Test("JSON round-trips back into a Recording")
    func jsonRoundTrips() throws {
        let original = exportFixture()
        let json = TranscriptExporter.export(original, as: .json)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Recording.self, from: Data(json.utf8))

        #expect(decoded == original)
    }

    @Test("an empty transcript produces empty subtitles rather than a stray header")
    func emptyTranscript() {
        var recording = exportFixture()
        recording.segments = []

        #expect(TranscriptExporter.export(recording, as: .srt).isEmpty)
        #expect(TranscriptExporter.export(recording, as: .plainText).isEmpty)
        // HTML and Markdown are documents, so they still say something.
        #expect(TranscriptExporter.export(recording, as: .html).contains("전사된 내용이 없습니다"))
    }

    @Test("a segment whose speaker is missing still exports under its raw id")
    func unknownSpeakerExports() {
        var recording = exportFixture()
        recording.speakers = []

        #expect(TranscriptExporter.export(recording, as: .srt).contains("me: 안녕하세요"))
    }

    @Test("suggested filenames use the format's extension")
    func suggestedFilenames() {
        let recording = exportFixture()
        #expect(
            TranscriptExporter.suggestedFilename(for: recording, format: .srt) == "주간 회의.srt")
        #expect(
            TranscriptExporter.suggestedFilename(for: recording, format: .vtt) == "주간 회의.vtt")
    }

    @Test("path separators in a title cannot escape into the filename")
    func filenameSanitised() {
        var recording = exportFixture()
        recording.title = "2026/07/21: 회의"

        let name = TranscriptExporter.suggestedFilename(for: recording, format: .plainText)

        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(name.hasSuffix(".txt"))
    }

    @Test("an untitled recording still gets a usable filename")
    func blankTitleFallsBack() {
        var recording = exportFixture()
        recording.title = "   "

        #expect(
            TranscriptExporter.suggestedFilename(for: recording, format: .markdown)
                == "transcript.md")
    }
}
