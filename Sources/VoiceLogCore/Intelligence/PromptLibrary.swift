import Foundation

/// One reusable instruction the user can run against a transcript.
///
/// The template is filled by substituting `{{transcript}}` (and, for chat, `{{question}}`),
/// which keeps custom prompts editable as plain text rather than as code.
public struct IntelligencePrompt: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    /// Sets the role. Kept separate from the template so the transcript never has to compete
    /// with the instructions for the model's attention.
    public var system: String
    /// Should contain `{{transcript}}`; anything else is passed through verbatim.
    public var template: String
    /// Built-in prompts cannot be deleted, only copied and edited.
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        system: String,
        template: String,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.title = title
        self.system = system
        self.template = template
        self.isBuiltIn = isBuiltIn
    }

    /// The template with `{{transcript}}` (and optionally `{{question}}` and `{{notes}}`) replaced.
    ///
    /// A template that forgot the placeholder would otherwise send the model instructions with
    /// nothing to apply them to, so the transcript is appended rather than dropped.
    public func filled(transcript: String, question: String = "", notes: String = "") -> String {
        var text = template
            .replacingOccurrences(of: "{{question}}", with: question)
            .replacingOccurrences(of: "{{notes}}", with: notes)
        if text.contains("{{transcript}}") {
            text = text.replacingOccurrences(of: "{{transcript}}", with: transcript)
        } else {
            text += "\n\n<transcript>\n\(transcript)\n</transcript>"
        }
        return text
    }
}

/// The prompts shipped with the app, plus whatever the user has added.
public enum PromptLibrary {

    /// Shared preamble. Two rules matter enough to repeat in every prompt: answer in the
    /// transcript's language, and do not invent what was not said — a summary that fabricates
    /// a decision is worse than no summary.
    private static var commonSystem: String {
        L10n.tr("prompt.common.system")
    }

    public static var builtIns: [IntelligencePrompt] {
        [
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                title: L10n.tr("회의 요약"),
                system: commonSystem,
                template: L10n.tr("prompt.summary.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                title: L10n.tr("액션 아이템"),
                system: commonSystem,
                template: L10n.tr("prompt.actionItems.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                title: L10n.tr("핵심 결정 사항"),
                system: commonSystem,
                template: L10n.tr("prompt.decisions.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
                title: L10n.tr("한 줄 요약"),
                system: commonSystem,
                template: L10n.tr("prompt.oneLiner.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
                title: L10n.tr("후속 이메일 초안"),
                system: commonSystem,
                template: L10n.tr("prompt.followUpEmail.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000006")!,
                title: L10n.tr("1:1 미팅"),
                system: commonSystem,
                template: L10n.tr("prompt.oneOnOne.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000007")!,
                title: L10n.tr("인터뷰 정리"),
                system: commonSystem,
                template: L10n.tr("prompt.interview.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000008")!,
                title: L10n.tr("스프린트 회고"),
                system: commonSystem,
                template: L10n.tr("prompt.sprintRetro.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!,
                title: L10n.tr("고객·세일즈 미팅"),
                system: commonSystem,
                template: L10n.tr("prompt.customerSales.template"),
                isBuiltIn: true),
            IntelligencePrompt(
                id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!,
                title: L10n.tr("기술 설계 리뷰"),
                system: commonSystem,
                template: L10n.tr("prompt.techDesign.template"),
                isBuiltIn: true),
        ]
    }

    public static let oneOnOneID = UUID(uuidString: "00000000-0000-0000-0000-000000000006")!
    public static let interviewID = UUID(uuidString: "00000000-0000-0000-0000-000000000007")!
    public static let sprintRetroID = UUID(uuidString: "00000000-0000-0000-0000-000000000008")!
    public static let customerSalesID = UUID(uuidString: "00000000-0000-0000-0000-000000000009")!
    public static let techDesignID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!

    /// Recommends meeting-type templates based on keywords in the recording's title and tags.
    public static func recommendedPrompts(
        for recording: Recording,
        available: [IntelligencePrompt] = builtIns
    ) -> [IntelligencePrompt] {
        let haystack = (
            [recording.title] + recording.tagList
        ).joined(separator: " ").lowercased()

        let rules: [(id: UUID, keywords: [String])] = [
            (oneOnOneID, ["1:1", "1-1", "1on1", "one-on-one", "원온원", "면담", "멘토링"]),
            (interviewID, ["interview", "인터뷰", "면접", "채용", "사용자 조사", "리서치", "user research"]),
            (sprintRetroID, ["retro", "retrospective", "회고", "스프린트", "sprint", "standup", "스크럼", "kpt"]),
            (customerSalesID, ["sales", "demo", "customer", "client", "영업", "세일즈", "고객", "데모", "제안", "계약", "발주"]),
            (techDesignID, ["rfc", "design review", "architecture", "tech", "설계", "아키텍처", "기술", "코드 리뷰", "스펙", "api"]),
        ]

        var matchedIDs: [UUID] = []
        for rule in rules {
            if rule.keywords.contains(where: { haystack.contains($0) }) {
                matchedIDs.append(rule.id)
            }
        }
        return matchedIDs.compactMap { id in available.first(where: { $0.id == id }) }
    }

    /// The prompt used for free-form questions in the chat pane.
    public static var chat: IntelligencePrompt {
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000FF")!,
            title: L10n.tr("대화"),
            system: commonSystem,
            template: L10n.tr("prompt.chat.template"),
            isBuiltIn: true)
    }

    /// The prompt used for automatic post-transcription meeting title generation.
    public static var titleGeneration: IntelligencePrompt {
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000FE")!,
            title: L10n.tr("제목 생성"),
            system: L10n.tr("prompt.title.system"),
            template: L10n.tr("prompt.title.template"),
            isBuiltIn: true)
    }

    /// Granola-style hybrid prompt: uses the user's own meeting scratchpad notes (`{{notes}}`)
    /// as the primary outline and enriches every point with verified context, decisions, and
    /// `[MM:SS]` citations from the transcript.
    public static var enhanceNotes: IntelligencePrompt {
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000FD")!,
            title: L10n.tr("내 메모 확장"),
            system: L10n.tr("prompt.enhanceNotes.system"),
            template: L10n.tr("prompt.enhanceNotes.template"),
            isBuiltIn: true)
    }

    /// Sanitizes an LLM-generated title (first non-empty line, stripped of markdown/quotes/prefixes).
    public static func cleanGeneratedTitle(_ raw: String, maxLength: Int = 60) -> String? {
        let firstLine =
            raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        guard !firstLine.isEmpty else { return nil }

        var cleaned = firstLine
        // Strip leading markdown headings or bullet markers.
        while cleaned.hasPrefix("#") || cleaned.hasPrefix("-") || cleaned.hasPrefix("*") {
            cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        // Strip common label prefixes.
        for prefix in ["제목:", "제목 :", "Title:", "Title :"] {
            if cleaned.lowercased().hasPrefix(prefix.lowercased()) {
                cleaned = String(cleaned.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        // Strip surrounding quotes and bold markers.
        let wrappers: [(String, String)] = [
            ("**", "**"), ("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’"), ("「", "」"),
        ]
        var didStrip = true
        while didStrip {
            didStrip = false
            for (open, close) in wrappers {
                if cleaned.hasPrefix(open), cleaned.hasSuffix(close),
                    cleaned.count > open.count + close.count
                {
                    cleaned = String(cleaned.dropFirst(open.count).dropLast(close.count))
                        .trimmingCharacters(in: .whitespaces)
                    didStrip = true
                }
            }
        }
        if cleaned.hasSuffix(".") && !cleaned.hasSuffix("...") {
            cleaned = String(cleaned.dropLast()).trimmingCharacters(in: .whitespaces)
        }

        guard !cleaned.isEmpty else { return nil }
        if cleaned.count > maxLength {
            cleaned = String(cleaned.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned
    }

    /// Merges the built-ins with the user's own, built-ins first, dropping any custom prompt
    /// that collides with a built-in identifier.
    public static func all(customPrompts: [IntelligencePrompt]) -> [IntelligencePrompt] {
        let reserved = Set(builtIns.map(\.id))
        return builtIns + customPrompts.filter { !reserved.contains($0.id) }
    }
}
