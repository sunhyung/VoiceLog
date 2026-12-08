import Foundation

/// One-click sharing formatters for Slack (`mrkdwn`), Follow-up Emails, and Highlight digests.
public enum ShareFormatters {

    /// Formats a meeting summary, action items, and highlights in Slack `mrkdwn` syntax.
    public static func slackMarkdown(for recording: Recording) -> String {
        var sections: [String] = []

        let dateStr = recording.createdAt.formatted(date: .abbreviated, time: .shortened)
        let durStr = formatDuration(recording.duration)
        let speakerNames = recording.speakers.map(\.displayName).joined(separator: ", ")

        var header = "*\(recording.title)*\n_\(dateStr) · \(durStr)"
        if !speakerNames.isEmpty {
            header += " · \(speakerNames)"
        }
        header += "_"
        sections.append(header)

        if let latestNote = (recording.notes ?? []).first {
            sections.append(convertMarkdownToSlack(latestNote.text))
        } else if recording.hasUserMemo {
            sections.append("*\(L10n.tr("share.section.memo"))*\n\(recording.trimmedUserMemo)")
        }

        let actions = recording.actionItemList
        if !actions.isEmpty {
            var lines = ["*\(L10n.tr("share.section.actions"))*"]
            for item in actions {
                let mark = item.isCompleted ? "☑" : "☐"
                var line = "\(mark) "
                if let owner = item.owner, !owner.isEmpty {
                    line += "*\(owner)*: "
                }
                line += item.text
                if let due = item.dueDateText, !due.isEmpty {
                    line += " _(\(due))_"
                }
                lines.append(line)
            }
            sections.append(lines.joined(separator: "\n"))
        }

        let highlights = recording.highlightedSegments
        if !highlights.isEmpty {
            var lines = ["*\(L10n.tr("share.section.highlights"))*"]
            for seg in highlights {
                let speaker = recording.displayName(forSpeakerID: seg.speakerID)
                let ts = formatTimecode(seg.range.start)
                lines.append("> `[\(ts)]` *\(speaker)*: \(seg.text)")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        if sections.count == 1 && !recording.segments.isEmpty {
            // Fallback when no notes, action items, or highlights exist yet: include excerpt.
            let preview = recording.segments.prefix(8).map { seg in
                let speaker = recording.displayName(forSpeakerID: seg.speakerID)
                return "• *\(speaker)*: \(seg.text)"
            }.joined(separator: "\n")
            sections.append(preview)
        }

        return sections.joined(separator: "\n\n")
    }

    /// Formats a clean plain-text follow-up email (subject + body) ready for Apple Mail.
    public static func followUpEmail(for recording: Recording) -> (subject: String, body: String) {
        let dateShort = recording.createdAt.formatted(date: .abbreviated, time: .omitted)
        let subject = L10n.tr("share.email.subject", recording.title, dateShort)

        var blocks: [String] = []
        blocks.append(L10n.tr("share.email.greeting", recording.title))

        let dateTime = recording.createdAt.formatted(date: .abbreviated, time: .shortened)
        let durStr = formatDuration(recording.duration)
        let speakers = recording.speakers.map(\.displayName).joined(separator: ", ")
        var meta = "\(L10n.tr("share.email.dateLabel")): \(dateTime) (\(durStr))"
        if !speakers.isEmpty {
            meta += "\n\(L10n.tr("share.email.attendeesLabel")): \(speakers)"
        }
        blocks.append(meta)

        if let latestNote = (recording.notes ?? []).first {
            blocks.append("[\(latestNote.promptTitle)]\n\(stripMarkdownDecorations(latestNote.text))")
        } else if recording.hasUserMemo {
            blocks.append("[\(L10n.tr("share.section.memo"))]\n\(recording.trimmedUserMemo)")
        }

        let actions = recording.actionItemList
        if !actions.isEmpty {
            var lines = ["[\(L10n.tr("share.section.actions"))]"]
            for item in actions {
                let mark = item.isCompleted ? "[x]" : "[ ]"
                var line = "- \(mark) "
                if let owner = item.owner, !owner.isEmpty {
                    line += "[\(owner)] "
                }
                line += item.text
                if let due = item.dueDateText, !due.isEmpty {
                    line += " (\(due))"
                }
                lines.append(line)
            }
            blocks.append(lines.joined(separator: "\n"))
        }

        let highlights = recording.highlightedSegments
        if !highlights.isEmpty {
            var lines = ["[\(L10n.tr("share.section.highlights"))]"]
            for seg in highlights {
                let speaker = recording.displayName(forSpeakerID: seg.speakerID)
                let ts = formatTimecode(seg.range.start)
                lines.append("- [\(ts)] \(speaker): \(seg.text)")
            }
            blocks.append(lines.joined(separator: "\n"))
        }

        return (subject, blocks.joined(separator: "\n\n"))
    }

    /// Formats only the user-highlighted segments of `recording` as clean Markdown.
    public static func highlightsMarkdown(for recording: Recording) -> String {
        let highlights = recording.highlightedSegments
        guard !highlights.isEmpty else { return "" }
        var lines = ["# \(recording.title) — \(L10n.tr("share.section.highlights"))", ""]
        for seg in highlights {
            let speaker = recording.displayName(forSpeakerID: seg.speakerID)
            let ts = formatTimecode(seg.range.start)
            let label = seg.highlight?.displayName ?? ""
            let badge = label.isEmpty ? "" : "[\(label)] "
            lines.append("- \(badge)`[\(ts)]` **\(speaker)**: \(seg.text)")
        }
        return lines.joined(separator: "\n")
    }

    /// Builds a safe `mailto:` fallback URL (truncating extremely long bodies to stay under URL limits).
    public static func mailtoURL(subject: String, body: String) -> URL? {
        let safeBody = body.count > 4_000 ? String(body.prefix(3_997)) + "…" : body
        var components = URLComponents()
        components.scheme = "mailto"
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: safeBody),
        ]
        return components.url
    }

    // MARK: - Helpers

    /// Converts common Markdown (`## Heading`, `**bold**`, `- item`) into Slack `mrkdwn`.
    public static func convertMarkdownToSlack(_ markdown: String) -> String {
        markdown
            .components(separatedBy: .newlines)
            .map { rawLine -> String in
                var line = rawLine
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("### ") {
                    line = "*\(trimmed.dropFirst(4))*"
                } else if trimmed.hasPrefix("## ") {
                    line = "*\(trimmed.dropFirst(3))*"
                } else if trimmed.hasPrefix("# ") {
                    line = "*\(trimmed.dropFirst(2))*"
                } else if trimmed.hasPrefix("- [ ] ") {
                    line = "☐ \(trimmed.dropFirst(6))"
                } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                    line = "☑ \(trimmed.dropFirst(6))"
                } else if trimmed.hasPrefix("- ") {
                    line = "• \(trimmed.dropFirst(2))"
                }
                return line.replacingOccurrences(of: "**", with: "*")
            }
            .joined(separator: "\n")
    }

    private static func stripMarkdownDecorations(_ markdown: String) -> String {
        markdown
            .components(separatedBy: .newlines)
            .map { rawLine -> String in
                var line = rawLine.trimmingCharacters(in: .whitespaces)
                while line.hasPrefix("#") {
                    line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return line.replacingOccurrences(of: "**", with: "")
            }
            .joined(separator: "\n")
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    private static func formatTimecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }
}
