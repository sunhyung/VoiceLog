import Foundation
import Testing

@testable import VoiceLogCore

/// Answers a canned response without touching the network.
///
/// The unit tests elsewhere check request assembly and single-line parsing; this exercises the
/// part in between — `URLSession.bytes`, the line loop, and the non-2xx path — which is where a
/// streaming client actually goes wrong.
private final class StubURLProtocol: URLProtocol {

    struct Stub: Sendable {
        var statusCode: Int = 200
        var body: String = ""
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

    static func current() -> Stub {
        lock.lock()
        defer { lock.unlock() }
        return stub
    }

    static var lastRequestBody: Data? {
        lock.lock()
        defer { lock.unlock() }
        return capturedBody
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let stub = Self.current()

        // `httpBody` is replaced by a stream inside the loading system, so read whichever of
        // the two this request actually carries.
        let body =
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
        Self.lock.lock()
        Self.capturedBody = body
        Self.lock.unlock()

        let response = HTTPURLResponse(
            url: request.url!, statusCode: stub.statusCode, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Serialized because the stub is process-wide state.
@Suite("LLMClient streaming", .serialized)
struct LLMStreamingTests {

    private func collect(
        _ configuration: LLMConfiguration, apiKey: String? = "k"
    ) async throws -> String {
        let client = LLMClient(session: StubURLProtocol.session())
        var result = ""
        for try await piece in client.stream(
            system: "s", user: "u", configuration: configuration, apiKey: apiKey)
        {
            result += piece
        }
        return result
    }

    @Test("an Anthropic stream is reassembled in order")
    func anthropicStreamReassembled() async throws {
        StubURLProtocol.set(
            .init(
                body: """
                    event: message_start
                    data: {"type":"message_start","message":{"id":"msg_1"}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"회의 "}}

                    event: content_block_delta
                    data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"요약"}}

                    event: message_stop
                    data: {"type":"message_stop"}

                    """))

        let text = try await collect(LLMConfiguration(provider: .anthropic))
        #expect(text == "회의 요약")
    }

    @Test("thinking deltas are not mistaken for the answer")
    func thinkingIsNotOutput() async throws {
        StubURLProtocol.set(
            .init(
                body: """
                    data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"음…"}}

                    data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"답"}}

                    """))

        #expect(try await collect(LLMConfiguration(provider: .anthropic)) == "답")
    }

    @Test("an OpenAI-shaped stream is reassembled and its terminator ignored")
    func openAIStreamReassembled() async throws {
        StubURLProtocol.set(
            .init(
                body: """
                    data: {"choices":[{"delta":{"role":"assistant"}}]}

                    data: {"choices":[{"delta":{"content":"안녕"}}]}

                    data: {"choices":[{"delta":{"content":"하세요"}}]}

                    data: [DONE]

                    """))

        #expect(try await collect(LLMConfiguration(provider: .ollama), apiKey: nil) == "안녕하세요")
    }

    @Test("a rejected request surfaces the provider's own message, not a generic failure")
    func errorBodyIsSurfaced() async {
        StubURLProtocol.set(
            .init(
                statusCode: 401,
                body:
                    #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
            ))

        let client = LLMClient(session: StubURLProtocol.session())
        do {
            _ = try await client.complete(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .anthropic), apiKey: "k")
            Issue.record("a 401 should not produce a successful completion")
        } catch let error as LLMError {
            let message = try? #require(error.errorDescription)
            #expect(message?.contains("invalid x-api-key") == true)
            #expect(message?.contains("401") == true)
        } catch {
            Issue.record("expected an LLMError, got \(error)")
        }
    }

    @Test("a stream carrying no text is reported rather than saved as an empty answer")
    func emptyAnswerIsAnError() async {
        StubURLProtocol.set(.init(body: "data: [DONE]\n\n"))

        await #expect(throws: LLMError.emptyResponse) {
            try await LLMClient(session: StubURLProtocol.session()).complete(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .ollama), apiKey: nil)
        }
    }

    @Test("the body that reaches the server is the one that was built")
    func requestBodyIsSent() async throws {
        StubURLProtocol.set(
            .init(
                body: """
                    data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"ok"}}

                    """))

        _ = try await collect(LLMConfiguration(provider: .anthropic))

        let data = try #require(StubURLProtocol.lastRequestBody)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["stream"] as? Bool == true)
        #expect(json["system"] as? String == "s")
    }
}
