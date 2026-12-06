import Foundation
import Testing
@testable import VoiceLogCore

@Suite("Tags & Pinning")
struct TagsAndPinningTests {

    @Test("normalizedTag strips leading hashes and collapses whitespace")
    func tagNormalization() {
        #expect(Recording.normalizedTag("  #스프린트 ") == "스프린트")
        #expect(Recording.normalizedTag("##Q3   기획") == "Q3 기획")
        #expect(Recording.normalizedTag("   ###   ") == nil)
        #expect(Recording.normalizedTag("") == nil)
    }

    @Test("togglingPinned, addingTag, and removingTag keep recording immutable and clean")
    func recordingTagAndPinMutations() {
        let base = Recording(title: "주간 회의", localeIdentifier: "ko-KR")
        #expect(!base.pinned)
        #expect(base.tagList.isEmpty)

        let pinned = base.togglingPinned()
        #expect(pinned.pinned)
        #expect(!pinned.togglingPinned().pinned)

        let tagged = base
            .addingTag("#스프린트")
            .addingTag("스프린트")
            .addingTag("1on1")
            .addingTag("1ON1")
        #expect(tagged.tagList == ["스프린트", "1on1"])

        let afterRemove = tagged.removingTag("스프린트")
        #expect(afterRemove.tagList == ["1on1"])

        let emptyAgain = afterRemove.removingTag("1on1")
        #expect(emptyAgain.tags == nil)
        #expect(emptyAgain.tagList.isEmpty)
    }

    @Test("RecordingSearch filters by query, tag, and pinnedOnly and aggregates allTags")
    func searchTagAndPinFiltering() {
        let r1 = Recording(
            title: "스프린트 리뷰", localeIdentifier: "ko-KR", isPinned: true,
            tags: ["스프린트", "개발"])
        let r2 = Recording(
            title: "1:1 면담", localeIdentifier: "ko-KR", isPinned: nil,
            tags: ["1on1", "개발"])
        let r3 = Recording(title: "잡담", localeIdentifier: "ko-KR")
        let all = [r1, r2, r3]

        #expect(RecordingSearch.filter(all, query: "", tag: "개발").map(\.id) == [r1.id, r2.id])
        #expect(RecordingSearch.filter(all, query: "", tag: "#개발", pinnedOnly: true).map(\.id) == [r1.id])
        #expect(RecordingSearch.filter(all, query: "#1on1").map(\.id) == [r2.id])
        #expect(RecordingSearch.allTags(in: all) == ["개발", "1on1", "스프린트"])
    }

    @Test("ObsidianExporter includes custom tags in YAML frontmatter without duplicates")
    func obsidianFrontmatterTags() {
        let rec = Recording(
            title: "제품 회의",
            localeIdentifier: "ko-KR",
            tags: ["스프린트 회의", "voicelog", "1on1"])
        let note = ObsidianExporter.note(for: rec)
        #expect(note.contains("  - voicelog\n"))
        #expect(note.contains("  - transcript\n"))
        #expect(note.contains("  - 스프린트-회의\n"))
        #expect(note.contains("  - 1on1\n"))
        // Should not duplicate `voicelog`.
        let occurrences = note.components(separatedBy: "  - voicelog").count - 1
        #expect(occurrences == 1)
    }

    @Test("MCPServer filters list_recordings and search_recordings by tag and pinned_only")
    func mcpTagAndPinFiltering() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-mcp-tags-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecordingStore(rootDirectory: dir)
        let r1 = Recording(
            title: "결제 아키텍처 회의",
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            duration: 120,
            localeIdentifier: "ko-KR",
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: "me",
                    range: TimeRange(start: 0, end: 5), text: "결제 게이트웨이를 교체합니다.", isFinal: true)
            ],
            isPinned: true,
            tags: ["결제", "아키텍처"])
        let r2 = Recording(
            title: "일반 잡담",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 60,
            localeIdentifier: "ko-KR",
            segments: [
                TranscriptSegment(
                    track: .microphone, speakerID: "me",
                    range: TimeRange(start: 0, end: 5), text: "결제 이야기도 잠깐 나왔어요.", isFinal: true)
            ],
            tags: ["잡담"])
        try await store.save(r1)
        try await store.save(r2)

        let server = MCPServer(store: store)
        let listReq =
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_recordings","arguments":{"tag":"결제","pinned_only":true}}}"#
        let listReply = try #require(await server.handleLine(listReq))
        #expect(listReply.contains(r1.id.uuidString))
        #expect(!listReply.contains(r2.id.uuidString))
        #expect(listReply.contains("아키텍처"))

        let searchReq =
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_recordings","arguments":{"query":"결제","tag":"잡담"}}}"#
        let searchReply = try #require(await server.handleLine(searchReq))
        #expect(!searchReply.contains(r1.id.uuidString))
        #expect(searchReply.contains(r2.id.uuidString))
    }
}
