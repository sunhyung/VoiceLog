import Foundation
import Testing

@testable import VoiceLogCore

/// Answers a canned response and records what was sent, without touching the network.
private final class WebhookStub: URLProtocol {

    struct Stub: Sendable {
        var statusCode: Int = 200
        var body: String = "ok"
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stub = Stub()
    nonisolated(unsafe) private static var capturedBody: Data?

    static func set(_ stub: Stub) {
        lock.lock()
        defer { lock.unlock() }
        Self.stub = stub
        capturedBody = nil
    }

    static var lastBody: Data? {
        lock.lock()
        defer { lock.unlock() }
        return capturedBody
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebhookStub.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let stub = Self.stub
        // The loading system swaps httpBody for a stream, so read whichever is present.
        Self.capturedBody =
            request.httpBody
            ?? request.httpBodyStream.map { stream -> Data in
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    data.append(contentsOf: buffer[0..<read])
                }
                return data
            }
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!, statusCode: stub.statusCode, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func webhookFixture(
    title: String = "주간 회의",
    notes: [IntelligenceNote] = [],
    importedFilename: String? = nil
) -> Recording {
    Recording(
        title: title,
        createdAt: Date(timeIntervalSince1970: 1_784_818_800),
        duration: 1812.5,
        localeIdentifier: "ko-KR",
        importedFilename: importedFilename,
        speakers: [
            Speaker(id: "s0", displayName: "김철수", track: .microphone, colorIndex: 0)
        ],
        segments: [
            TranscriptSegment(
                track: .microphone, speakerID: "s0",
                range: TimeRange(start: 0, end: 4), text: "안녕하세요", isFinal: true),
            TranscriptSegment(
                track: .microphone, speakerID: "s0",
                range: TimeRange(start: 5, end: 9), text: "배포는 화요일입니다", isFinal: true),
        ],
        notes: notes.isEmpty ? nil : notes)
}

// MARK: - URL validation

@Suite("Webhook URL validation")
struct WebhookURLTests {

    @Test("https and http hooks are accepted")
    func acceptsHTTPSchemes() {
        #expect(WebhookSender.isValidURL("https://hooks.zapier.com/hooks/catch/123/abc"))
        #expect(WebhookSender.isValidURL("http://localhost:5678/webhook/test"))
        #expect(WebhookSender.isValidURL("  https://example.com/hook  "))
    }

    @Test("a file URL is refused, so a pasted hook cannot become a local write")
    func rejectsFileScheme() {
        #expect(!WebhookSender.isValidURL("file:///etc/passwd"))
        #expect(!WebhookSender.isValidURL("/Users/me/notes.txt"))
    }

    @Test("other schemes and non-URLs are refused")
    func rejectsOthers() {
        for value in ["javascript:alert(1)", "ftp://example.com", "", "   ", "https://"] {
            #expect(!WebhookSender.isValidURL(value))
        }
    }

    @Test("plain http to the internet is flagged, since a transcript would travel in the clear")
    func flagsInsecureDestinations() {
        #expect(WebhookSender.isInsecure("http://example.com/hook"))
        #expect(!WebhookSender.isInsecure("https://example.com/hook"))
    }

    @Test("a local hook is not flagged, because nothing leaves the machine")
    func localHooksAreNotFlagged() {
        #expect(!WebhookSender.isInsecure("http://localhost:5678/webhook"))
        #expect(!WebhookSender.isInsecure("http://127.0.0.1:5678/webhook"))
        #expect(!WebhookSender.isInsecure("http://nas.local/hook"))
    }
}

// MARK: - Payload

@Suite("Webhook payload")
struct WebhookPayloadTests {

    private func json(_ recording: Recording) throws -> [String: Any] {
        let data = try WebhookSender.payload(for: recording)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("the payload carries the meeting's identity and language")
    func carriesMetadata() throws {
        let object = try json(webhookFixture())

        #expect(object["title"] as? String == "주간 회의")
        #expect(object["language"] as? String == "ko-KR")
        #expect(object["duration"] as? Double == 1812.5)
        #expect(object["speakers"] as? [String] == ["김철수"])
    }

    @Test("the date is ISO-8601, which is what automations parse")
    func dateIsISO8601() throws {
        let created = try #require(json(webhookFixture())["createdAt"] as? String)

        #expect(created.contains("T"))
        #expect(created.hasPrefix("2026-"))
        // It must round-trip through a standard parser.
        #expect(ISO8601DateFormatter().date(from: created) != nil)
    }

    @Test("segments keep their timing and attribution")
    func segmentsAreStructured() throws {
        let segments = try #require(json(webhookFixture())["segments"] as? [[String: Any]])

        #expect(segments.count == 2)
        #expect(segments[0]["speaker"] as? String == "김철수")
        #expect(segments[0]["text"] as? String == "안녕하세요")
        #expect(segments[0]["start"] as? Double == 0)
        #expect(segments[1]["end"] as? Double == 9)
    }

    @Test("a flat transcript is included, so an automation need not reassemble it")
    func includesFlatText() throws {
        let text = try #require(json(webhookFixture())["text"] as? String)

        #expect(text == "안녕하세요\n배포는 화요일입니다")
    }

    @Test("AI notes ride along when there are any, and are absent when there are not")
    func includesNotesOnlyWhenPresent() throws {
        #expect(try json(webhookFixture())["notes"] == nil)

        let summary = IntelligenceNote(
            promptTitle: "회의 요약", text: "배포는 화요일.", model: "claude-opus-4-8")
        let notes = try #require(
            json(webhookFixture(notes: [summary]))["notes"] as? [[String: String]])

        #expect(notes.first?["title"] == "회의 요약")
    }

    @Test("local track filenames are not sent, since the receiver cannot read them")
    func omitsLocalPaths() throws {
        let object = try json(webhookFixture())

        #expect(object["microphoneTrackFilename"] == nil)
        #expect(object["systemTrackFilename"] == nil)
    }

    @Test("an imported recording names its source file")
    func includesSource() throws {
        let object = try json(webhookFixture(importedFilename: "interview.m4a"))

        #expect(object["source"] as? String == "interview.m4a")
    }
}

// MARK: - Request

@Suite("Webhook request")
struct WebhookRequestTests {

    @Test("the transcript is POSTed as JSON")
    func postsJSON() throws {
        let request = try WebhookSender.makeRequest(
            for: webhookFixture(), to: "https://example.com/hook")

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.url?.absoluteString == "https://example.com/hook")
    }

    @Test("an unusable address is refused before anything is sent")
    func refusesBadURL() {
        #expect(throws: WebhookSender.WebhookError.invalidURL("file:///etc/passwd")) {
            try WebhookSender.makeRequest(for: webhookFixture(), to: "file:///etc/passwd")
        }
    }
}

// MARK: - Sending

/// Serialized because the stub is process-wide state.
@Suite("Webhook sending", .serialized)
struct WebhookSendTests {

    @Test("a hook that accepts the transcript reports its status")
    func successfulSend() async throws {
        WebhookStub.set(.init(statusCode: 200))

        let status = try await WebhookSender.send(
            webhookFixture(), to: "https://example.com/hook", session: WebhookStub.session())

        #expect(status == 200)
    }

    @Test("the body that reaches the hook is the transcript that was built")
    func bodyArrivesIntact() async throws {
        WebhookStub.set(.init(statusCode: 200))

        _ = try await WebhookSender.send(
            webhookFixture(), to: "https://example.com/hook", session: WebhookStub.session())

        let data = try #require(WebhookStub.lastBody)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["title"] as? String == "주간 회의")
        #expect((object["segments"] as? [[String: Any]])?.count == 2)
    }

    @Test("a 2xx other than 200 is still success")
    func acceptsAny2xx() async throws {
        WebhookStub.set(.init(statusCode: 204, body: ""))

        let status = try await WebhookSender.send(
            webhookFixture(), to: "https://example.com/hook", session: WebhookStub.session())

        #expect(status == 204)
    }

    @Test("a rejection surfaces the hook's own message, not a bare status code")
    func failureCarriesBody() async {
        WebhookStub.set(
            .init(statusCode: 400, body: #"{"error":"missing required field: email"}"#))

        do {
            _ = try await WebhookSender.send(
                webhookFixture(), to: "https://example.com/hook", session: WebhookStub.session())
            Issue.record("a 400 should not be reported as success")
        } catch let error as WebhookSender.WebhookError {
            let message = error.errorDescription ?? ""
            #expect(message.contains("missing required field"))
            #expect(message.contains("400"))
        } catch {
            Issue.record("expected a WebhookError, got \(error)")
        }
    }
}
