import Foundation

/// Which service answers a summarisation or chat request.
///
/// Two wire formats cover every provider worth supporting: Anthropic's Messages API, and the
/// OpenAI chat-completions shape that OpenAI, Groq, xAI, DeepSeek, OpenRouter, Ollama and
/// LM Studio all speak. Everything else is a base URL and a default model.
///
/// The local options come first deliberately. Every other part of this app processes audio on
/// this Mac and sends nothing anywhere; a transcript of a private meeting is exactly the kind
/// of thing that should not leave it by accident. Ollama and LM Studio keep that property, so
/// they are the default and the cloud providers are an explicit choice.
public enum LLMProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case ollama
    case lmStudio
    case anthropic
    case openAI
    case groq
    case openRouter
    case deepSeek
    case xAI
    case custom

    public var id: String { rawValue }

    /// How the request and response are shaped on the wire.
    public var wireFormat: LLMWireFormat {
        self == .anthropic ? .anthropicMessages : .openAIChatCompletions
    }

    /// True when the request never leaves this machine.
    public var isLocal: Bool {
        self == .ollama || self == .lmStudio
    }

    /// True when a key must be supplied before the provider will answer.
    ///
    /// `custom` is `false` because an OpenAI-compatible endpoint on a private network often has
    /// no auth at all; the key is sent when one has been stored, and omitted when it has not.
    public var requiresAPIKey: Bool {
        switch self {
        case .ollama, .lmStudio, .custom: return false
        case .anthropic, .openAI, .groq, .openRouter, .deepSeek, .xAI: return true
        }
    }

    public var displayName: String {
        switch self {
        case .ollama: return "Ollama (로컬)"
        case .lmStudio: return "LM Studio (로컬)"
        case .anthropic: return "Anthropic"
        case .openAI: return "OpenAI"
        case .groq: return "Groq"
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .xAI: return "xAI"
        case .custom: return "사용자 지정 엔드포인트"
        }
    }

    /// Where requests go when the user has not overridden the base URL.
    public var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://localhost:11434"
        case .lmStudio: return "http://localhost:1234"
        case .anthropic: return "https://api.anthropic.com"
        case .openAI: return "https://api.openai.com"
        case .groq: return "https://api.groq.com/openai"
        case .openRouter: return "https://openrouter.ai/api"
        case .deepSeek: return "https://api.deepseek.com"
        case .xAI: return "https://api.x.ai"
        case .custom: return ""
        }
    }

    /// A sensible starting model. Editable — model names churn faster than this code will.
    public var defaultModel: String {
        switch self {
        case .ollama: return "llama3.1:8b"
        case .lmStudio: return "local-model"
        case .anthropic: return "claude-opus-4-8"
        case .openAI: return "gpt-4o"
        case .groq: return "llama-3.3-70b-versatile"
        case .openRouter: return "anthropic/claude-opus-4-8"
        case .deepSeek: return "deepseek-chat"
        case .xAI: return "grok-4"
        case .custom: return ""
        }
    }

    public var summary: String {
        isLocal
            ? "전사 내용이 이 Mac을 벗어나지 않습니다."
            : "전사 내용이 \(displayName) 서버로 전송됩니다."
    }
}

public enum LLMWireFormat: String, Codable, Sendable {
    /// `POST /v1/messages` — Anthropic's own API.
    case anthropicMessages
    /// `POST /v1/chat/completions` — the shape every other provider here accepts.
    case openAIChatCompletions
}

/// Everything needed to reach a provider, minus the API key (which lives in the Keychain).
public struct LLMConfiguration: Codable, Sendable, Equatable {
    public var provider: LLMProvider
    /// Empty means "use `provider.defaultBaseURL`". Stored separately so switching providers
    /// and switching back does not silently keep a stale override.
    public var baseURLOverride: String
    public var model: String
    /// Upper bound on the reply. Meeting summaries run long; the default leaves room.
    public var maxOutputTokens: Int
    /// Anthropic only. Lets the model reason before answering, which measurably helps with
    /// "what did we actually decide" questions. Turn it off for Anthropic models older than
    /// Claude 4.6, which reject the parameter.
    public var adaptiveThinking: Bool

    public init(
        provider: LLMProvider = .ollama,
        baseURLOverride: String = "",
        model: String = "",
        maxOutputTokens: Int = 8192,
        adaptiveThinking: Bool = true
    ) {
        self.provider = provider
        self.baseURLOverride = baseURLOverride
        self.model = model.isEmpty ? provider.defaultModel : model
        self.maxOutputTokens = maxOutputTokens
        self.adaptiveThinking = adaptiveThinking
    }

    /// Decodes leniently so a settings file written by an older build — or by a newer one that
    /// has since gained a field — still loads instead of throwing the user's whole
    /// configuration away.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let provider = try container.decodeIfPresent(LLMProvider.self, forKey: .provider) ?? .ollama
        self.provider = provider
        self.baseURLOverride =
            try container.decodeIfPresent(String.self, forKey: .baseURLOverride) ?? ""
        let model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        self.model = model.isEmpty ? provider.defaultModel : model
        self.maxOutputTokens =
            try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens) ?? 8192
        self.adaptiveThinking =
            try container.decodeIfPresent(Bool.self, forKey: .adaptiveThinking) ?? true
    }

    public var baseURL: String {
        let trimmed = baseURLOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? provider.defaultBaseURL : trimmed
        // A trailing slash would produce `//v1/messages`, which some gateways reject.
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    /// The full URL a request is sent to, or `nil` when the base is unusable.
    public var endpointURL: URL? {
        guard !baseURL.isEmpty else { return nil }
        let path =
            provider.wireFormat == .anthropicMessages ? "/v1/messages" : "/v1/chat/completions"
        return URL(string: baseURL + path)
    }

    /// Whether this configuration is complete enough to attempt a request.
    public func isUsable(hasAPIKey: Bool) -> Bool {
        guard endpointURL != nil else { return false }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return hasAPIKey || !provider.requiresAPIKey
    }
}
