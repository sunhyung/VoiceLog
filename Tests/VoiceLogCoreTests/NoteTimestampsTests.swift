import Foundation
import Testing
@testable import VoiceLogCore

@Suite("NoteTimestamps")
struct NoteTimestampsTests {

    @Test("parses mm:ss, h:mm:ss, bracketed, and range timestamps")
    func parsesValidFormats() {
        #expect(NoteTimestamps.parse("00:05") == 5)
        #expect(NoteTimestamps.parse("03:12") == 192)
        #expect(NoteTimestamps.parse("3:12") == 192)
        #expect(NoteTimestamps.parse("[12:34]") == 754)
        #expect(NoteTimestamps.parse("1:02:15") == 3735)
        #expect(NoteTimestamps.parse("[03:12-03:45]") == 192)
        #expect(NoteTimestamps.parse("[03:12–03:45]") == 192)
    }

    @Test("rejects invalid or non-timestamp tokens")
    func rejectsInvalidFormats() {
        #expect(NoteTimestamps.parse("") == nil)
        #expect(NoteTimestamps.parse("03:60") == nil)
        #expect(NoteTimestamps.parse("1:60:00") == nil)
        #expect(NoteTimestamps.parse("abc:de") == nil)
        #expect(NoteTimestamps.parse("42") == nil)
    }

    @Test("round-trips seek URLs and rejects other schemes")
    func seekURLRoundTrip() throws {
        let url = try #require(NoteTimestamps.url(for: 192))
        #expect(url.absoluteString == "voicelog-seek://192")
        #expect(NoteTimestamps.seconds(from: url) == 192)

        let https = try #require(URL(string: "https://example.com/192"))
        #expect(NoteTimestamps.seconds(from: https) == nil)
    }

    @Test("linkifies bracketed timestamps while preserving existing markdown links")
    func linkifiesAndParsesAsAttributedMarkdown() throws {
        let raw = "- 인증 방식 결정 [03:12] 및 배포 일정 [1:02:15] (참고: [03:12](https://example.com))"
        let linked = NoteTimestamps.linkify(raw)

        #expect(linked.contains("[\\[03:12\\]](voicelog-seek://192)"))
        #expect(linked.contains("[\\[1:02:15\\]](voicelog-seek://3735)"))
        #expect(linked.contains("[03:12](https://example.com)"))

        let attributed = try AttributedString(
            markdown: linked,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let links = attributed.runs.compactMap { run -> (String, URL)? in
            guard let link = run.link else { return nil }
            let text = String(attributed[run.range].characters)
            return (text, link)
        }
        #expect(links.count == 3)
        #expect(links[0].0 == "[03:12]")
        #expect(links[0].1.absoluteString == "voicelog-seek://192")
        #expect(links[1].0 == "[1:02:15]")
        #expect(links[1].1.absoluteString == "voicelog-seek://3735")
        #expect(links[2].1.absoluteString == "https://example.com")
    }

    @Test("targetSegment picks containing segment or nearest segment")
    func targetSegmentResolution() {
        let seg1 = TranscriptSegment(
            track: .microphone, speakerID: "me",
            range: TimeRange(start: 10, end: 20), text: "첫 번째", isFinal: true)
        let seg2 = TranscriptSegment(
            track: .system, speakerID: "s1",
            range: TimeRange(start: 60, end: 75), text: "두 번째", isFinal: true)
        let recording = Recording(
            title: "회의", duration: 90, localeIdentifier: "ko-KR", segments: [seg1, seg2])

        #expect(NoteTimestamps.targetSegment(in: recording, at: 15)?.id == seg1.id)
        #expect(NoteTimestamps.targetSegment(in: recording, at: 55)?.id == seg2.id)
        #expect(NoteTimestamps.targetSegment(in: recording, at: 25)?.id == seg1.id)

        let empty = Recording(title: "빈 녹음", localeIdentifier: "ko-KR")
        #expect(NoteTimestamps.targetSegment(in: empty, at: 10) == nil)
    }
}
