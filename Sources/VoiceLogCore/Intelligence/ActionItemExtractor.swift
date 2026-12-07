import Foundation

/// Extracts structured ``ActionItem`` tasks from either existing Markdown AI notes (instant,
/// zero LLM calls) or a dedicated AI extraction prompt.
public enum ActionItemExtractor {

    public static let promptID = UUID(uuidString: "00000000-0000-0000-0000-0000000000FB")!

    public static var prompt: IntelligencePrompt {
        IntelligencePrompt(
            id: promptID,
            title: L10n.tr("액션 아이템 추출"),
            system: L10n.tr("prompt.extractActions.system"),
            template: L10n.tr("prompt.extractActions.template"),
            isBuiltIn: true)
    }

    /// Parses structured `OWNER | TASK | DUE` lines emitted by the extraction prompt.
    /// Falls back cleanly to markdown bullet parsing if the model returned bullets instead.
    public static func parseLLMOutput(_ raw: String) -> [ActionItem] {
        var items: [ActionItem] = []
        var seen = Set<String>()

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let cleanedLine = stripLeadingBullet(line)
            guard cleanedLine.contains("|") else { continue }

            let cols = cleanedLine.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard cols.count >= 2 else { continue }

            let ownerRaw = stripPlaceholder(cols[0])
            let task = stripTimecodes(stripBold(cols[1]))
            let dueRaw = cols.count >= 3 ? stripPlaceholder(cols[2]) : nil

            guard task.count >= 2 else { continue }
            let key = task.lowercased()
            guard seen.insert(key).inserted else { continue }

            items.append(
                ActionItem(
                    text: task,
                    owner: ownerRaw,
                    dueDateText: dueRaw,
                    isCompleted: false))
        }

        if !items.isEmpty { return items }
        return parseFromMarkdown(raw)
    }

    /// Deterministically harvests checklist / action-item bullets from an existing Markdown AI
    /// note (e.g. "액션 아이템" or "회의 요약" notes) with zero extra LLM calls.
    public static func parseFromMarkdown(_ markdown: String) -> [ActionItem] {
        let lines = markdown.components(separatedBy: .newlines)
        let actionHeadingKeywords = [
            "액션", "할 일", "후속", "다음 단계", "action", "next step", "todo", "to-do",
            "follow-up", "follow up", "try",
        ]

        var hasExplicitCheckboxes = false
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- [ ] ") || t.hasPrefix("- [x] ") || t.hasPrefix("- [X] ")
                || t.hasPrefix("* [ ] ") || t.hasPrefix("* [x] ") || t.hasPrefix("* [X] ")
            {
                hasExplicitCheckboxes = true
                break
            }
        }

        var inActionSection = false
        var sawAnyHeading = false
        var results: [ActionItem] = []
        var seen = Set<String>()

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if trimmed.hasPrefix("#") {
                sawAnyHeading = true
                let heading = trimmed.drop(while: { $0 == "#" }).lowercased()
                inActionSection = actionHeadingKeywords.contains(where: { heading.contains($0) })
                continue
            }

            let isCheckbox =
                trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("- [x] ")
                || trimmed.hasPrefix("- [X] ") || trimmed.hasPrefix("* [ ] ")
                || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ")
            let isBullet =
                isCheckbox || trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")
                || trimmed.hasPrefix("• ")
                || trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil

            guard isBullet else { continue }

            // If the note has headings, only harvest bullets inside action headings OR explicit checkboxes.
            if sawAnyHeading && !inActionSection && !isCheckbox {
                continue
            }
            if !sawAnyHeading && hasExplicitCheckboxes && !isCheckbox {
                continue
            }

            let isCompleted =
                trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ")

            let body = stripTimecodes(stripLeadingBullet(trimmed))
            guard body.count >= 3 else { continue }

            let (owner, task, due) = splitOwnerAndDue(from: body)
            guard task.count >= 2 else { continue }
            let key = task.lowercased()
            guard seen.insert(key).inserted else { continue }

            results.append(
                ActionItem(
                    text: task,
                    owner: owner,
                    dueDateText: due,
                    isCompleted: isCompleted))
        }

        return results
    }

    // MARK: - Helpers

    private static func stripLeadingBullet(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        for prefix in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "* [X] ", "- ", "* ", "• "] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
                break
            }
        }
        if let range = s.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripBold(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripTimecodes(_ text: String) -> String {
        let cleaned = text.replacingOccurrences(
            of: #"\[\d{1,2}:\d{2}(?::\d{2})?\]"#,
            with: "",
            options: .regularExpression)
        return cleaned.replacingOccurrences(
            of: #"\s{2,}"#, with: " ", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripPlaceholder(_ raw: String) -> String? {
        let s = stripBold(raw)
        let emptyValues: Set<String> = [
            "", "-", "—", "none", "n/a", "tbd", "미정", "없음", "미지정",
        ]
        return emptyValues.contains(s.lowercased()) ? nil : s
    }

    /// Extracts optional leading `**Owner**: task` or `[Owner] task` and trailing `(기한: ...)` / `(by ...)`.
    private static func splitOwnerAndDue(from body: String) -> (owner: String?, task: String, due: String?) {
        var text = body
        var owner: String?
        var due: String?

        // Leading "**Owner**: task" or "Owner: task" (owner <= 24 chars without punctuation)
        if let match = text.range(of: #"^\*\*([^*:]{1,24})\*\*\s*[:：]\s*"#, options: .regularExpression) {
            let matched = String(text[match])
            owner = stripPlaceholder(
                matched.replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: ":", with: "")
                    .replacingOccurrences(of: "：", with: ""))
            text.removeSubrange(match)
        } else if let match = text.range(of: #"^\[([^\]]{1,24})\]\s*"#, options: .regularExpression) {
            let matched = String(text[match])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            owner = stripPlaceholder(matched)
            text.removeSubrange(match)
        }

        // Trailing "(기한: 금요일)" or "(Due: Friday)"
        if let match = text.range(
            of: #"\s*[\(（](?:기한|마감|due|by)\s*[:：]?\s*([^)）]{1,30})[\)）]\s*$"#,
            options: [.regularExpression, .caseInsensitive])
        {
            let inner = String(text[match])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "()（）"))
            let stripped = inner.replacingOccurrences(
                of: #"^(?:기한|마감|due|by)\s*[:：]?\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive])
            due = stripPlaceholder(stripped)
            text.removeSubrange(match)
        }

        return (owner, stripBold(text), due)
    }
}
