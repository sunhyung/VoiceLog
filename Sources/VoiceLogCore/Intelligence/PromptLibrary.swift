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

    /// The template with `{{transcript}}` (and optionally `{{question}}`) replaced.
    ///
    /// A template that forgot the placeholder would otherwise send the model instructions with
    /// nothing to apply them to, so the transcript is appended rather than dropped.
    public func filled(transcript: String, question: String = "") -> String {
        var text = template.replacingOccurrences(of: "{{question}}", with: question)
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
    private static let commonSystem = """
        당신은 회의록 분석 도우미입니다. 아래 규칙을 반드시 지키세요.
        - 전사 내용에 실제로 있는 것만 사용하세요. 추측하거나 지어내지 마세요.
        - 전사에 없는 내용을 물으면 "전사 내용에 없습니다"라고 답하세요.
        - 전사와 같은 언어로 답하세요.
        - 화자 이름은 전사에 적힌 그대로 사용하세요.
        - 주요 발언이나 결정의 근거 시점이 있으면 전사의 타임코드 형식([mm:ss] 또는 [h:mm:ss])으로 함께 표기하세요.
        """

    public static let builtIns: [IntelligencePrompt] = [
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            title: "회의 요약",
            system: commonSystem,
            template: """
                다음 회의 전사를 요약하세요.

                형식:
                ## 개요
                2~3문장으로 회의의 목적과 결론.

                ## 주요 논의
                - 항목별로, 누가 무엇을 말했는지 포함해서.

                ## 결정 사항
                - 확정된 것만. 없으면 "없음".

                ## 후속 조치
                - 담당자와 함께. 없으면 "없음".

                <transcript>
                {{transcript}}
                </transcript>
                """,
            isBuiltIn: true),
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            title: "액션 아이템",
            system: commonSystem,
            template: """
                다음 전사에서 실행해야 할 일만 뽑아 목록으로 만드세요.
                각 항목은 `- [ ] (담당자) 할 일 — 기한` 형식으로 쓰고, 담당자나 기한이 언급되지
                않았다면 그 자리에 "미정"이라고 쓰세요. 실행 항목이 없으면 "액션 아이템 없음"만
                출력하세요.

                <transcript>
                {{transcript}}
                </transcript>
                """,
            isBuiltIn: true),
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            title: "핵심 결정 사항",
            system: commonSystem,
            template: """
                다음 전사에서 내려진 결정만 정리하세요. 각 결정마다 무엇을 결정했는지, 누가
                결정했는지, 어떤 근거가 언급되었는지 한 항목으로 쓰세요. 논의만 되고 확정되지
                않은 것은 "보류" 항목으로 따로 묶으세요.

                <transcript>
                {{transcript}}
                </transcript>
                """,
            isBuiltIn: true),
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
            title: "한 줄 요약",
            system: commonSystem,
            template: """
                다음 전사를 한 문장으로 요약하세요. 다른 말은 덧붙이지 마세요.

                <transcript>
                {{transcript}}
                </transcript>
                """,
            isBuiltIn: true),
        IntelligencePrompt(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
            title: "후속 이메일 초안",
            system: commonSystem,
            template: """
                다음 회의 내용을 참석자들에게 공유할 이메일 초안으로 작성하세요. 제목 한 줄,
                본문은 인사 → 결정 사항 → 각자의 할 일 → 맺음말 순서로. 전사에 없는 약속이나
                일정을 만들어내지 마세요.

                <transcript>
                {{transcript}}
                </transcript>
                """,
            isBuiltIn: true),
    ]

    /// The prompt used for free-form questions in the chat pane.
    public static let chat = IntelligencePrompt(
        id: UUID(uuidString: "00000000-0000-0000-0000-0000000000FF")!,
        title: "대화",
        system: commonSystem,
        template: """
            아래는 회의 전사입니다.

            <transcript>
            {{transcript}}
            </transcript>

            질문: {{question}}
            """,
        isBuiltIn: true)

    /// The prompt used for automatic post-transcription meeting title generation.
    public static let titleGeneration = IntelligencePrompt(
        id: UUID(uuidString: "00000000-0000-0000-0000-0000000000FE")!,
        title: "제목 생성",
        system: """
            당신은 회의 제목을 짓는 도우미입니다.
            - 전사 내용의 핵심 주제를 15~30자 이내의 간결한 제목 한 줄로만 출력하세요.
            - 따옴표, 마크다운 기호(#, **), 번호, 접두사("제목:")를 절대 붙이지 마세요.
            - 전사와 같은 언어로 작성하세요.
            """,
        template: """
            다음 회의 전사의 핵심 주제를 담은 짧은 제목 한 줄만 출력하세요.

            <transcript>
            {{transcript}}
            </transcript>
            """,
        isBuiltIn: true)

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
