import Foundation

/// Quick mid-meeting AI assistant queries that run against the live caption stream while a
/// recording is still in progress — never interrupting audio capture.
public enum LiveCopilotMode: Equatable, Sendable {
    /// Summarizes the most recent stretch of conversation ("What did I just miss?").
    case recentCatchup
    /// Summarizes key topics and decisions from the meeting so far.
    case meetingSoFar
    /// Answers a quick custom question during the meeting.
    case custom(String)

    public var displayTitle: String {
        switch self {
        case .recentCatchup: return L10n.tr("방금 무슨 얘기 했지?")
        case .meetingSoFar: return L10n.tr("지금까지 핵심 정리")
        case .custom(let q): return q
        }
    }
}

/// Builds concise prompts for mid-meeting AI catch-up from live captions and personal notes.
public enum LiveCopilot {

    public static let recentCatchupCharacterWindow = 2_800

    public static var systemPrompt: String {
        L10n.tr("prompt.liveCopilot.system")
    }

    /// Slices the live caption stream appropriately for `mode` and formats the user prompt.
    /// Returns `nil` when both `liveCaption` and `memo` are empty.
    public static func userPrompt(
        mode: LiveCopilotMode,
        liveCaption: String,
        memo: String = "",
        characterLimit: Int = 8_000
    ) -> String? {
        let trimmedCaption = liveCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMemo = memo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCaption.isEmpty || !trimmedMemo.isEmpty else { return nil }

        let limit = max(600, characterLimit)
        let excerpt: String
        switch mode {
        case .recentCatchup:
            let window = min(limit, recentCatchupCharacterWindow)
            excerpt = tailExcerpt(trimmedCaption, limit: window)
        case .meetingSoFar, .custom:
            excerpt = tailExcerpt(trimmedCaption, limit: limit)
        }

        let instruction: String
        switch mode {
        case .recentCatchup:
            instruction = L10n.tr("prompt.liveCopilot.recentCatchup")
        case .meetingSoFar:
            instruction = L10n.tr("prompt.liveCopilot.meetingSoFar")
        case .custom(let question):
            instruction = L10n.tr("prompt.liveCopilot.custom", question)
        }

        var sections: [String] = [instruction]
        if !trimmedMemo.isEmpty {
            sections.append("<my_notes>\n\(String(trimmedMemo.prefix(1_200)))\n</my_notes>")
        }
        if !excerpt.isEmpty {
            sections.append("<live_captions>\n\(excerpt)\n</live_captions>")
        }
        return sections.joined(separator: "\n\n")
    }

    static func tailExcerpt(_ text: String, limit: Int) -> String {
        guard limit > 0, text.count > limit else { return text }
        let idx = text.index(text.endIndex, offsetBy: -limit)
        let slice = text[idx...]
        if let space = slice.firstIndex(of: " ") {
            return String(slice[slice.index(after: space)...])
        }
        return String(slice)
    }
}
