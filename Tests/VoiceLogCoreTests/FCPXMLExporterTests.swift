import Foundation
import Testing

@testable import VoiceLogCore

@Suite("FCPXMLExporter")
struct FCPXMLExporterTests {

    private func makeRecording() -> Recording {
        let speaker1 = Speaker(id: "spk-1", displayName: "홍길동", track: .microphone, colorIndex: 0)
        let speaker2 = Speaker(id: "spk-2", displayName: "김철수", track: .system, colorIndex: 1)

        let seg1 = TranscriptSegment(
            id: UUID(),
            track: .microphone,
            speakerID: "spk-1",
            range: TimeRange(start: 1.5, end: 4.2),
            text: "첫 번째 & 발언",
            isFinal: true)

        let seg2 = TranscriptSegment(
            id: UUID(),
            track: .system,
            speakerID: "spk-2",
            range: TimeRange(start: 5.0, end: 8.5),
            text: "두 번째 <발언>",
            isFinal: true)

        return Recording(
            title: "FCPXML 테스트 프로젝트",
            duration: 10.0,
            localeIdentifier: "ko-KR",
            speakers: [speaker1, speaker2],
            segments: [seg1, seg2])
    }

    @Test("exports valid FCPXML with XML header and doctype")
    func exportsHeaderAndDoctype() {
        let recording = makeRecording()
        let xml = FCPXMLExporter.export(recording)

        #expect(xml.contains("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        #expect(xml.contains("<!DOCTYPE fcpxml>"))
        #expect(xml.contains("<fcpxml version=\"1.10\">"))
        #expect(xml.contains("</fcpxml>"))
    }

    @Test("properly escapes XML entities in title and segment texts")
    func escapesEntities() {
        let recording = makeRecording()
        let xml = FCPXMLExporter.export(recording)

        #expect(xml.contains("&amp;"))
        #expect(xml.contains("&lt;발언&gt;"))
        #expect(!xml.contains("첫 번째 & 발언")) // Unescaped & must not appear
    }

    @Test("generates title clips for each segment with frame-aligned timing offsets")
    func titleClipsTiming() {
        let recording = makeRecording()
        let xml = FCPXMLExporter.export(recording)

        // 1.5s at 29.97fps (30000/1001) -> 45 frames -> 45045/30000s
        // duration 2.7s -> 81 frames -> 81081/30000s
        #expect(xml.contains("offset=\"45045/30000s\""))
        #expect(xml.contains("duration=\"81081/30000s\""))

        // Speaker names included in styled text
        #expect(xml.contains("[홍길동]"))
        #expect(xml.contains("[김철수]"))
    }

    @Test("integrates into TranscriptExporter format list")
    func transcriptExporterIntegration() {
        let recording = makeRecording()
        let exported = TranscriptExporter.export(recording, as: .fcpxml)

        #expect(TranscriptFormat.allCases.contains(.fcpxml))
        #expect(TranscriptFormat.fcpxml.fileExtension == "fcpxml")
        #expect(exported.contains("<fcpxml"))
    }
}
