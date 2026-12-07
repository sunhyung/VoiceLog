import Foundation

public enum LLMError: LocalizedError, Equatable {
    case notConfigured
    case invalidEndpoint(String)
    case missingAPIKey(String)
    /// The server answered, but not with success. Carries the body so the provider's own
    /// message reaches the user — it is almost always more useful than anything invented here.
    case http(status: Int, body: String)
    case transport(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return L10n.tr("AI 제공자가 설정되지 않았습니다. 설정에서 모델을 지정하세요.")
        case .invalidEndpoint(let url):
            return L10n.tr("엔드포인트 주소가 올바르지 않습니다: %@", url)
        case .missingAPIKey(let provider):
            return L10n.tr("%@의 API 키가 없습니다. 설정에서 입력하세요.", provider)
        case .http(let status, let body):
            let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? L10n.tr("요청이 실패했습니다 (HTTP %d).", status)
                : L10n.tr("요청이 실패했습니다 (HTTP %d): %@", status, String(detail.prefix(400)))
        case .transport(let message):
            return L10n.tr("서버에 연결하지 못했습니다: %@", message)
        case .emptyResponse:
            return L10n.tr("모델이 빈 응답을 반환했습니다.")
        }
    }
}

/// Talks to a chat model over HTTP, streaming the reply back as it arrives.
///
/// There is no official Anthropic SDK for Swift, so the Messages API is called directly:
/// `POST /v1/messages` with `x-api-key` and `anthropic-version: 2023-06-01`. Every other
/// provider here speaks the OpenAI chat-completions shape, so two request builders cover all
/// of them.
///
/// Streaming rather than a single blocking call is not just for the typing effect: a summary
/// of an hour-long meeting can take a local model minutes, and a request that produces nothing
/// until it finishes is indistinguishable from one that has hung.
public struct LLMClient: Sendable {

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            // Generous, because a local model on a busy machine is slow but not broken. This
            // is the gap *between* bytes, not the total, so a long answer never trips it.
            configuration.timeoutIntervalForRequest = 180
            configuration.timeoutIntervalForResource = 3600
            self.session = URLSession(configuration: configuration)
        }
    }

    // MARK: - Requests

    /// Builds the HTTP request for one exchange. Separated from sending so it can be checked
    /// without a network. HTTP providers only — the CLI path never builds a request.
    public func makeRequest(
        system: String,
        user: String,
        configuration: LLMConfiguration,
        apiKey: String?,
        stream: Bool = true
    ) throws -> URLRequest {
        guard !configuration.provider.usesHeadlessCLI,
            !configuration.provider.usesAppleIntelligence
        else { throw LLMError.notConfigured }
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasKey = !key.isEmpty
        guard configuration.isUsable(hasAPIKey: hasKey) else {
            if configuration.provider.requiresAPIKey && !hasKey {
                throw LLMError.missingAPIKey(configuration.provider.displayName)
            }
            throw LLMError.notConfigured
        }
        guard let url = configuration.endpointURL else {
            throw LLMError.invalidEndpoint(configuration.baseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any]
        switch configuration.provider.wireFormat {
        case .anthropicMessages:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = Self.anthropicBody(
                system: system, user: user, configuration: configuration, stream: stream)
        case .openAIChatCompletions:
            if hasKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            body = Self.openAIBody(
                system: system, user: user, configuration: configuration, stream: stream)
        case .commandLine, .appleFoundationModels:
            // Unreachable: `makeRequest` rejects non-HTTP providers up front, and `stream`
            // routes them to their dedicated runners. Present only for exhaustiveness.
            throw LLMError.notConfigured
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    static func anthropicBody(
        system: String, user: String, configuration: LLMConfiguration, stream: Bool
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "max_tokens": configuration.maxOutputTokens,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        if stream { body["stream"] = true }
        if configuration.adaptiveThinking {
            // Adaptive is the only on-mode on current models; a fixed `budget_tokens` is
            // rejected with a 400 there. Reading a whole meeting and working out what was
            // actually decided is exactly the kind of task this helps with.
            body["thinking"] = ["type": "adaptive"]
        }
        return body
    }

    static func openAIBody(
        system: String, user: String, configuration: LLMConfiguration, stream: Bool
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "max_tokens": configuration.maxOutputTokens,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        if stream { body["stream"] = true }
        return body
    }

    // MARK: - Streaming

    /// Yields the reply in pieces as the server produces it — or as the subprocess prints
    /// them, for CLI providers. `complete` funnels through here, so summaries, questions and
    /// translations all work over the CLI with no further changes.
    public func stream(
        system: String,
        user: String,
        configuration: LLMConfiguration,
        apiKey: String?
    ) -> AsyncThrowingStream<String, Error> {
        if configuration.provider.usesAppleIntelligence {
            return AppleIntelligenceRunner().stream(
                system: system,
                user: user,
                maxOutputTokens: configuration.maxOutputTokens)
        }
        if configuration.provider.usesHeadlessCLI {
            return HeadlessCLIRunner().run(
                command: configuration.cliCommand,
                system: system,
                user: user,
                model: configuration.model)
        }
        return httpStream(system: system, user: user, configuration: configuration, apiKey: apiKey)
    }

    private func httpStream(
        system: String,
        user: String,
        configuration: LLMConfiguration,
        apiKey: String?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest(
                        system: system, user: user, configuration: configuration, apiKey: apiKey)
                    let (bytes, response) = try await session.bytes(for: request)

                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else {
                        // The error body arrives on the same stream; collecting it is the only
                        // way to show the provider's own explanation.
                        var detail = ""
                        for try await line in bytes.lines where detail.count < 2000 {
                            detail += line
                        }
                        throw LLMError.http(status: status, body: detail)
                    }

                    let format = configuration.provider.wireFormat
                    for try await line in bytes.lines {
                        guard let text = SSEParser.text(from: line, format: format) else {
                            continue
                        }
                        continuation.yield(text)
                    }
                    continuation.finish()
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: LLMError.transport(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The whole reply as one string. Used for intermediate steps whose partial output nobody
    /// is watching, such as summarising one chunk of a long meeting.
    public func complete(
        system: String,
        user: String,
        configuration: LLMConfiguration,
        apiKey: String?
    ) async throws -> String {
        var result = ""
        for try await piece in stream(
            system: system, user: user, configuration: configuration, apiKey: apiKey)
        {
            result += piece
        }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LLMError.emptyResponse }
        return trimmed
    }
}

// MARK: - Server-sent events

/// Extracts assistant text from one line of a server-sent-event stream.
///
/// Both wire formats send `data: {json}` lines, but they nest the text differently, and both
/// interleave events carrying no text at all (ping, usage, role announcements, thinking
/// blocks). Those return `nil` rather than an empty string so callers cannot mistake a
/// heartbeat for output.
enum SSEParser {

    static func text(from line: String, format: LLMWireFormat) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return nil }
        guard let data = payload.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        switch format {
        case .anthropicMessages: return anthropicText(object)
        case .openAIChatCompletions: return openAIText(object)
        case .commandLine, .appleFoundationModels: return nil
        }
    }

    private static func anthropicText(_ object: [String: Any]) -> String? {
        // Only `text_delta` is output. `thinking_delta` carries the model's reasoning, which
        // the API returns with empty text by default and which is not the answer anyway.
        guard object["type"] as? String == "content_block_delta",
            let delta = object["delta"] as? [String: Any],
            delta["type"] as? String == "text_delta",
            let text = delta["text"] as? String, !text.isEmpty
        else { return nil }
        return text
    }

    private static func openAIText(_ object: [String: Any]) -> String? {
        guard let choices = object["choices"] as? [[String: Any]],
            let delta = choices.first?["delta"] as? [String: Any],
            let text = delta["content"] as? String, !text.isEmpty
        else { return nil }
        return text
    }
}
