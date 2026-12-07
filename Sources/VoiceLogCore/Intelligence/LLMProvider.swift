import Foundation

/// Which service answers a summarisation or chat request.
///
/// Two wire formats cover every HTTP provider worth supporting: Anthropic's Messages API, and
/// the OpenAI chat-completions shape that OpenAI, Groq, xAI, DeepSeek, OpenRouter, Ollama and
/// LM Studio all speak. Everything else is a base URL and a default model. A headless CLI
/// (`claude -p`) stands apart from both: no HTTP from this app at all, the transcript goes
/// through the user's own CLI login instead.
///
/// The local options come first deliberately. Every other part of this app processes audio on
/// this Mac and sends nothing anywhere; a transcript of a private meeting is exactly the kind
/// of thing that should not leave it by accident. Ollama and LM Studio keep that property, so
/// they are the default and the cloud providers are an explicit choice.
public enum LLMProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case appleIntelligence
    case ollama
    case lmStudio
    case claudeCode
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
        switch self {
        case .appleIntelligence: return .appleFoundationModels
        case .anthropic: return .anthropicMessages
        case .claudeCode: return .commandLine
        default: return .openAIChatCompletions
        }
    }

    /// True when answered directly by macOS's built-in Apple Intelligence model (`FoundationModels`).
    public var usesAppleIntelligence: Bool { self == .appleIntelligence }

    /// True when the answer comes from a local subprocess rather than HTTP.
    public var usesHeadlessCLI: Bool { self == .claudeCode }

    /// True when the request never leaves this machine.
    ///
    /// The CLI runs here but sends the transcript to Anthropic under the user's own login,
    /// so it is cloud, not local.
    public var isLocal: Bool {
        self == .appleIntelligence || self == .ollama || self == .lmStudio
    }

    /// True when a key must be supplied before the provider will answer.
    ///
    /// `custom` is `false` because an OpenAI-compatible endpoint on a private network often has
    /// no auth at all; the key is sent when one has been stored, and omitted when it has not.
    /// `claudeCode` is `false` because auth belongs to the CLI (`claude login`), not to this app.
    public var requiresAPIKey: Bool {
        switch self {
        case .appleIntelligence, .ollama, .lmStudio, .custom, .claudeCode: return false
        case .anthropic, .openAI, .groq, .openRouter, .deepSeek, .xAI: return true
        }
    }

    public var displayName: String {
        switch self {
        case .appleIntelligence: return L10n.tr("Apple Intelligence (온디바이스)")
        case .ollama: return L10n.tr("Ollama (로컬)")
        case .lmStudio: return L10n.tr("LM Studio (로컬)")
        case .claudeCode: return "Claude Code CLI"
        case .anthropic: return "Anthropic"
        case .openAI: return "OpenAI"
        case .groq: return "Groq"
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .xAI: return "xAI"
        case .custom: return L10n.tr("사용자 지정 엔드포인트")
        }
    }

    /// Where requests go when the user has not overridden the base URL.
    ///
    /// Empty for the CLI and Apple Intelligence: there is no URL.
    public var defaultBaseURL: String {
        switch self {
        case .appleIntelligence: return ""
        case .ollama: return "http://localhost:11434"
        case .lmStudio: return "http://localhost:1234"
        case .claudeCode: return ""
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
    ///
    /// Empty for the CLI: it means "whatever `claude` would use on its own", and the flag
    /// is omitted rather than sent blank.
    public var defaultModel: String {
        switch self {
        case .appleIntelligence: return "Apple Intelligence"
        case .ollama: return "llama3.1:8b"
        case .lmStudio: return "local-model"
        case .claudeCode: return ""
        case .anthropic: return "claude-opus-4-8"
        case .openAI: return "gpt-4o"
        case .groq: return "llama-3.3-70b-versatile"
        case .openRouter: return "anthropic/claude-opus-4-8"
        case .deepSeek: return "deepseek-chat"
        case .xAI: return "grok-4"
        case .custom: return ""
        }
    }

    /// Character budget per transcript chunk before map-reduce condensation kicks in.
    /// Apple Intelligence's on-device 4K-token context window needs tighter chunking so long
    /// meetings still summarize reliably without overflowing the context window.
    public var recommendedChunkLimit: Int {
        usesAppleIntelligence ? 4_500 : TranscriptPrompt.defaultChunkLimit
    }

    /// Character budget for cross-meeting Q&A context packing.
    public var recommendedCrossMeetingLimit: Int {
        usesAppleIntelligence ? 5_000 : CrossMeetingContext.defaultCharacterLimit
    }

    /// Character budget per translation batch.
    public var recommendedTranslationBatchLimit: Int {
        usesAppleIntelligence ? 1_800 : TranscriptTranslator.defaultBatchLimit
    }

    public var summary: String {
        if usesAppleIntelligence {
            return L10n.tr("llm.provider.appleIntelligence.summary")
        }
        if usesHeadlessCLI {
            return L10n.tr("llm.provider.cli.summary")
        }
        return isLocal
            ? L10n.tr("전사 내용이 이 Mac을 벗어나지 않습니다.")
            : L10n.tr("전사 내용이 %@ 서버로 전송됩니다.", displayName)
    }
}

public enum LLMWireFormat: String, Codable, Sendable {
    /// macOS built-in `FoundationModels` (`SystemLanguageModel`), zero HTTP or subprocesses.
    case appleFoundationModels
    /// `POST /v1/messages` — Anthropic's own API.
    case anthropicMessages
    /// `POST /v1/chat/completions` — the shape every other provider here accepts.
    case openAIChatCompletions
    /// No HTTP at all: the prompt goes to a subprocess's stdin.
    case commandLine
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
    /// Headless-CLI providers only: the command to run, e.g. `"claude"`. A bare name is
    /// resolved through the login-shell PATH at run time; an absolute path is used as-is.
    public var cliCommand: String

    public init(
        provider: LLMProvider = .ollama,
        baseURLOverride: String = "",
        model: String = "",
        maxOutputTokens: Int = 8192,
        adaptiveThinking: Bool = true,
        cliCommand: String = "claude"
    ) {
        self.provider = provider
        self.baseURLOverride = baseURLOverride
        self.model = model.isEmpty ? provider.defaultModel : model
        self.maxOutputTokens = maxOutputTokens
        self.adaptiveThinking = adaptiveThinking
        self.cliCommand = cliCommand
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
        self.cliCommand =
            try container.decodeIfPresent(String.self, forKey: .cliCommand) ?? "claude"
    }

    public var baseURL: String {
        let trimmed = baseURLOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? provider.defaultBaseURL : trimmed
        // A trailing slash would produce `//v1/messages`, which some gateways reject.
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    /// The full URL a request is sent to, or `nil` when the base is unusable — and always
    /// `nil` for CLI and Apple Intelligence providers, which have no URL to send anything to.
    public var endpointURL: URL? {
        guard !provider.usesHeadlessCLI, !provider.usesAppleIntelligence, !baseURL.isEmpty else {
            return nil
        }
        let path =
            provider.wireFormat == .anthropicMessages ? "/v1/messages" : "/v1/chat/completions"
        return URL(string: baseURL + path)
    }

    /// Whether this configuration is complete enough to attempt a request.
    ///
    /// For Apple Intelligence, usability tracks `AppleIntelligenceRunner.isAvailable`.
    /// For the CLI the bar is a non-blank command: whether the binary actually resolves is
    /// checked when it runs, and the failure names the missing command rather than a vague
    /// "not configured".
    public func isUsable(hasAPIKey: Bool) -> Bool {
        if provider.usesAppleIntelligence {
            return AppleIntelligenceRunner.isAvailable
        }
        if provider.usesHeadlessCLI {
            return !cliCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard endpointURL != nil else { return false }
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return hasAPIKey || !provider.requiresAPIKey
    }
}
