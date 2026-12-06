import Foundation
import OSLog

/// Posts a finished transcript to a URL.
///
/// One generic webhook covers Zapier, Make and n8n at once — all three are, from this app's
/// side, a URL that accepts a JSON POST. Building three named integrations would mean three
/// sets of credentials and three APIs to track as they change, for no capability the user does
/// not already get from pasting a hook URL.
///
/// Deliberately not `LLMClient`: that speaks two chat protocols with per-provider auth and
/// server-sent events. This sends one body and reads a status code.
public enum WebhookSender {

    public enum WebhookError: LocalizedError, Equatable {
        case invalidURL(String)
        case http(status: Int, body: String)
        case transport(String)

        public var errorDescription: String? {
            switch self {
            case .invalidURL(let url):
                return L10n.tr("웹훅 주소가 올바르지 않습니다: %@", url)
            case .http(let status, let body):
                let detail = body.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? L10n.tr("웹훅 요청이 실패했습니다 (HTTP %d).", status)
                    : L10n.tr(
                        "웹훅 요청이 실패했습니다 (HTTP %d): %@",
                        status, String(detail.prefix(300)))
            case .transport(let message):
                return L10n.tr("웹훅 서버에 연결하지 못했습니다: %@", message)
            }
        }
    }

    private static let log = Logger(subsystem: "app.voicelog", category: "WebhookSender")

    // MARK: - Validation

    /// Whether this is somewhere a transcript can be sent.
    ///
    /// `https` and `http` only. A transcript is the private contents of a meeting, and every
    /// other scheme either cannot receive one or would mean something quite different — `file:`
    /// would turn a pasted hook URL into a local write.
    public static func isValidURL(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            return false
        }
        guard scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false
    }

    /// True when the destination is not encrypted.
    ///
    /// Surfaced rather than blocked: a hook on `localhost` or a home lab is a legitimate use,
    /// but sending a meeting transcript in the clear across the internet is a decision the user
    /// should make knowingly.
    public static func isInsecure(_ string: String) -> Bool {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
            url.scheme?.lowercased() == "http"
        else { return false }
        let host = url.host?.lowercased() ?? ""
        return !(host == "localhost" || host == "127.0.0.1" || host == "::1"
            || host.hasSuffix(".local"))
    }

    // MARK: - Payload

    /// The JSON body sent to the hook.
    ///
    /// Built by hand rather than encoding `Recording` directly. The stored shape is this app's
    /// private business and changes when its storage changes; a webhook payload is a contract
    /// with someone else's automation, and breaking it silently during a refactor would be far
    /// worse than the small duplication here. Track filenames are deliberately absent — they
    /// name files on a Mac the receiver cannot read.
    public static func payload(for recording: Recording) throws -> Data {
        var object: [String: Any] = [
            "id": recording.id.uuidString,
            "title": recording.title,
            "createdAt": iso8601String(recording.createdAt),
            "duration": recording.duration,
            "language": recording.localeIdentifier,
            "speakers": recording.speakers.map(\.displayName),
            "segments": recording.segments.map { segment in
                [
                    "start": segment.range.start,
                    "end": segment.range.end,
                    "speaker": recording.displayName(forSpeakerID: segment.speakerID),
                    "text": segment.text,
                ]
            },
            // A flat transcript too: most automations want to drop the text into a field and
            // would otherwise have to reassemble it from the segment array themselves.
            "text": recording.segments.map(\.text).joined(separator: "\n"),
        ]
        if let source = recording.importedFilename {
            object["source"] = source
        }
        if let notes = recording.notes, !notes.isEmpty {
            object["notes"] = notes.map { ["title": $0.promptTitle, "text": $0.text] }
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func iso8601String(_ date: Date) -> String {
        // Built per call: ISO8601DateFormatter is a mutable class, so a shared static instance
        // would be a data race between two concurrent sends.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Builds the request without sending it, so it can be checked without a network.
    public static func makeRequest(for recording: Recording, to urlString: String) throws
        -> URLRequest
    {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidURL(trimmed), let url = URL(string: trimmed) else {
            throw WebhookError.invalidURL(urlString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("VoiceLog", forHTTPHeaderField: "User-Agent")
        request.httpBody = try payload(for: recording)
        return request
    }

    // MARK: - Sending

    /// Posts the transcript and returns the status code the hook answered with.
    public static func send(
        _ recording: Recording, to urlString: String, session: URLSession = .shared
    ) async throws -> Int {
        let request = try makeRequest(for: recording, to: urlString)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw WebhookError.transport(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            // The hook's own reply is what says which field it disliked; a bare status code
            // leaves the user with nothing to act on.
            let body = String(decoding: data.prefix(2000), as: UTF8.self)
            log.error("Webhook rejected the transcript: HTTP \(status)")
            throw WebhookError.http(status: status, body: body)
        }
        return status
    }
}
