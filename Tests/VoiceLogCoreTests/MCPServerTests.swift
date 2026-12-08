import Foundation
import Testing

@testable import VoiceLogCore

@Suite("MCPServer")
struct MCPServerTests {

    private func makeFixtureStore() async throws -> (URL, RecordingStore, Recording) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-mcp-test-\(UUID().uuidString)", isDirectory: true)
        let store = RecordingStore(rootDirectory: dir)

        let speaker1 = Speaker(id: Speaker.localUserID, displayName: "나", track: .microphone, colorIndex: 0)
        let speaker2 = Speaker(id: "system-1", displayName: "김민수", track: .system, colorIndex: 1)

        let seg1 = TranscriptSegment(
            track: .microphone,
            speakerID: speaker1.id,
            range: TimeRange(start: 0, end: 4),
            text: "오늘 백엔드 API 스펙 확정 회의를 시작하겠습니다.",
            isFinal: true)
        let seg2 = TranscriptSegment(
            track: .system,
            speakerID: speaker2.id,
            range: TimeRange(start: 4.5, end: 9.0),
            text: "네, 결제 엔드포인트는 금요일까지 배포할 예정입니다.",
            isFinal: true)

        let note = IntelligenceNote(
            promptTitle: "회의 요약",
            text: "## 개요\n백엔드 API 스펙 및 결제 엔드포인트 배포 일정 확정.",
            model: "claude-opus")

        let translation = TranslatedTranscript(
            languageIdentifier: "en",
            texts: [
                seg1.id.uuidString: "Let's start today's backend API spec meeting.",
                seg2.id.uuidString: "Yes, the payment endpoint will be deployed by Friday.",
            ],
            model: "claude-opus")

        let recording = Recording(
            title: "백엔드 API 스펙 회의",
            duration: 120,
            localeIdentifier: "ko-KR",
            speakers: [speaker1, speaker2],
            segments: [seg1, seg2],
            notes: [note],
            translations: [translation])

        try await store.save(recording)
        return (dir, store, recording)
    }

    private func parseJSON(_ line: String?) throws -> [String: Any] {
        let str = try #require(line)
        let data = try #require(str.data(using: .utf8))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("initialize handshake and notifications/initialized follow JSON-RPC 2.0")
    func initializeHandshake() async throws {
        let server = MCPServer()
        let response = await server.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
        )
        let json = try parseJSON(response)
        #expect(json["id"] as? Int == 1)
        let result = try #require(json["result"] as? [String: Any])
        #expect(result["protocolVersion"] as? String == "2025-06-18")
        let info = try #require(result["serverInfo"] as? [String: Any])
        #expect(info["name"] as? String == "voicelog-mcp")

        // Notifications without an `id` produce no reply.
        let notifReply = await server.handleLine(
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        #expect(notifReply == nil)
    }

    @Test("tools/list advertises all ten MCP v2 tools")
    func toolsListContainsAllTools() async throws {
        let server = MCPServer()
        let response = await server.handleLine(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let json = try parseJSON(response)
        let result = try #require(json["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })

        #expect(names == [
            "list_recordings",
            "search_recordings",
            "get_recording",
            "get_transcript",
            "get_notes",
            "get_recent_summary",
            "list_action_items",
            "add_action_item",
            "toggle_action_item",
            "list_highlights",
        ])
    }

    @Test("list_recordings, search_recordings, get_transcript, and get_notes return stored meeting data")
    func readToolsReturnFixtureData() async throws {
        let (dir, store, rec) = try await makeFixtureStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = MCPServer(store: store)

        // 1. search_recordings by Korean keyword
        let searchResp = await server.handleLine(
            #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"search_recordings","arguments":{"query":"결제"}}}"#
        )
        let searchJSON = try parseJSON(searchResp)
        let searchResult = try #require(searchJSON["result"] as? [String: Any])
        #expect(searchResult["isError"] as? Bool == false)
        let searchContent = try #require((searchResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(searchContent.contains(rec.id.uuidString))
        #expect(searchContent.contains("결제 엔드포인트"))

        // 2. get_transcript in translated English markdown
        let transcriptReq =
            #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"get_transcript","arguments":{"id":"\#(rec.id.uuidString)","format":"text","translation_language":"en"}}}"#
        let transcriptResp = await server.handleLine(transcriptReq)
        let transcriptJSON = try parseJSON(transcriptResp)
        let transcriptResult = try #require(transcriptJSON["result"] as? [String: Any])
        let transcriptText = try #require(
            (transcriptResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(transcriptText.contains("backend API spec meeting"))
        #expect(transcriptText.contains("payment endpoint"))

        // 3. get_notes returns saved AI summary
        let notesReq =
            #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"get_notes","arguments":{"id":"\#(rec.id.uuidString)"}}}"#
        let notesResp = await server.handleLine(notesReq)
        let notesJSON = try parseJSON(notesResp)
        let notesResult = try #require(notesJSON["result"] as? [String: Any])
        let notesText = try #require(
            (notesResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(notesText.contains("회의 요약"))
        #expect(notesText.contains("배포 일정 확정"))

        // 4. get_recent_summary includes latest note
        let recentResp = await server.handleLine(
            #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"get_recent_summary","arguments":{"count":3}}}"#
        )
        let recentJSON = try parseJSON(recentResp)
        let recentResult = try #require(recentJSON["result"] as? [String: Any])
        let recentText = try #require(
            (recentResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(recentText.contains("백엔드 API 스펙 회의"))
    }

    @Test("unknown methods return JSON-RPC -32601 and invalid UUIDs report tool errors")
    func errorHandling() async throws {
        let server = MCPServer()
        let unknown = try parseJSON(
            await server.handleLine(#"{"jsonrpc":"2.0","id":99,"method":"bogus/method"}"#))
        let errObj = try #require(unknown["error"] as? [String: Any])
        #expect(errObj["code"] as? Int == -32601)

        let badID = try parseJSON(
            await server.handleLine(
                #"{"jsonrpc":"2.0","id":100,"method":"tools/call","params":{"name":"get_recording","arguments":{"id":"not-a-uuid"}}}"#
            ))
        let result = try #require(badID["result"] as? [String: Any])
        #expect(result["isError"] as? Bool == true)
    }
}
