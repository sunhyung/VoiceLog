import Foundation

/// Context carried over from the most recent previous occurrence of a recurring meeting
/// (e.g. weekly sync or 1:1) when starting a new recording.
public struct RecurringMeetingMatch: Equatable, Sendable {
    public let previousRecording: Recording
    public let openActionItems: [ActionItem]
    public let latestSummaryExcerpt: String?

    public init(
        previousRecording: Recording,
        openActionItems: [ActionItem],
        latestSummaryExcerpt: String?
    ) {
        self.previousRecording = previousRecording
        self.openActionItems = openActionItems
        self.latestSummaryExcerpt = latestSummaryExcerpt
    }

    /// Formats a clean Markdown snippet suitable for pasting into the live meeting scratchpad.
    public func formattedMemoSnippet() -> String {
        var lines: [String] = []
        let dateStr = previousRecording.createdAt.formatted(date: .abbreviated, time: .omitted)
        lines.append(L10n.tr("recurring.memoHeader", previousRecording.title, dateStr))
        if !openActionItems.isEmpty {
            for item in openActionItems {
                if let owner = item.owner, !owner.isEmpty {
                    lines.append("- [ ] [\(owner)] \(item.text)")
                } else {
                    lines.append("- [ ] \(item.text)")
                }
            }
        } else if let excerpt = latestSummaryExcerpt, !excerpt.isEmpty {
            lines.append(excerpt)
        }
        return lines.joined(separator: "\n")
    }
}

/// Finds the most recent prior meeting belonging to the same recurring series (matching by
/// normalized title or shared participant names) so open follow-ups can be surfaced automatically.
public enum RecurringMeetingMatcher {

    /// Finds the newest recording in `recordings` matching `title` or `attendees`.
    public static func findPrevious(
        title: String?,
        attendees: [String] = [],
        in recordings: [Recording],
        excludingID: UUID? = nil
    ) -> RecurringMeetingMatch? {
        let targetTokens = normalizedTitleTokens(title ?? "")
        let targetNorm = targetTokens.joined(separator: " ")
        let targetAttendees = Set(
            attendees
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { $0.count >= 2 })

        guard !targetNorm.isEmpty || targetAttendees.count >= 2 else { return nil }

        let candidates = recordings
            .filter { $0.id != excludingID }
            .sorted { $0.createdAt > $1.createdAt }

        for candidate in candidates {
            if isMatch(
                candidate: candidate,
                targetNorm: targetNorm,
                targetTokens: Set(targetTokens),
                targetAttendees: targetAttendees)
            {
                let openItems = candidate.actionItemList.filter { !$0.isCompleted }
                let excerpt = summaryExcerpt(for: candidate)
                if !openItems.isEmpty || excerpt != nil {
                    return RecurringMeetingMatch(
                        previousRecording: candidate,
                        openActionItems: openItems,
                        latestSummaryExcerpt: excerpt)
                }
                // Even if no notes or open tasks exist yet, still link the immediate previous
                // meeting if it has a transcript.
                if !candidate.segments.isEmpty {
                    return RecurringMeetingMatch(
                        previousRecording: candidate,
                        openActionItems: [],
                        latestSummaryExcerpt: nil)
                }
            }
        }
        return nil
    }

    /// Strips dates, episode/round numbers, and punctuation so "주간 스프린트 (12/07)" and
    /// "주간 스프린트 #14" normalize to the same series key.
    public static func normalizedTitleTokens(_ raw: String) -> [String] {
        var s = raw.lowercased()
        // Strip ISO dates, slash dates, Korean dates, and issue/round markers
        let patterns = [
            #"\b20\d{2}[-./년\s]+\d{1,2}[-./월\s]+\d{1,2}일?\b"#,
            #"\b\d{1,2}[-./]\d{1,2}\b"#,
            #"\b\d{1,2}월\s*\d{1,2}일\b"#,
            #"#\d+"#,
            #"\b\d+차\b"#,
            #"\bweek\s*\d+\b"#,
            #"\bw\d{1,2}\b"#,
        ]
        for pattern in patterns {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let cleaned = s.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned)
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 1 }
    }

    private static func isMatch(
        candidate: Recording,
        targetNorm: String,
        targetTokens: Set<String>,
        targetAttendees: Set<String>
    ) -> Bool {
        if !targetNorm.isEmpty {
            let candTokens = normalizedTitleTokens(candidate.title)
            let candNorm = candTokens.joined(separator: " ")
            if !candNorm.isEmpty {
                if candNorm == targetNorm { return true }
                let candSet = Set(candTokens)
                let inter = targetTokens.intersection(candSet).count
                let union = targetTokens.union(candSet).count
                if union > 0 && Double(inter) / Double(union) >= 0.6 {
                    return true
                }
            }
        }

        if targetAttendees.count >= 2 {
            let candNames = Set(
                (candidate.speakers.map(\.displayName) + (candidate.suggestedSpeakers ?? []))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { $0.count >= 2 })
            if targetAttendees.intersection(candNames).count >= 2 {
                return true
            }
        }

        return false
    }

    private static func summaryExcerpt(for recording: Recording) -> String? {
        guard let note = (recording.notes ?? []).first else { return nil }
        let lines = note.text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        let joined = lines.prefix(4).joined(separator: "\n")
        return joined.count > 260 ? String(joined.prefix(257)) + "…" : joined
    }
}
