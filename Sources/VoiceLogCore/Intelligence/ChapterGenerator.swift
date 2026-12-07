import Foundation

/// Prompt and parser for generating clickable topic chapters (`[MM:SS] Title`) from a transcript.
public enum ChapterGenerator {

    public static let promptID = UUID(uuidString: "00000000-0000-0000-0000-0000000000FC")!

    public static var prompt: IntelligencePrompt {
        IntelligencePrompt(
            id: promptID,
            title: L10n.tr("챕터 목차"),
            system: L10n.tr("prompt.chapters.system"),
            template: L10n.tr("prompt.chapters.template"),
            isBuiltIn: true)
    }

    /// Parses LLM output lines such as `[00:00] Opening`, `- [04:15] Pricing`, or `1:02:10 - Q&A`
    /// into sorted, deduplicated ``RecordingChapter`` items clamped to `duration`.
    public static func parse(_ raw: String, duration: TimeInterval) -> [RecordingChapter] {
        let pattern = #"^\s*(?:[-*•]|\d+\.)?\s*\[?(\d{1,2}:\d{2}(?::\d{2})?)\]?\s*[-–—:|]?\s*(.+?)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var parsed: [RecordingChapter] = []
        var seenSeconds = Set<Int>()

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            guard let match = regex.firstMatch(in: line, range: fullRange),
                match.numberOfRanges >= 3
            else { continue }

            let timeString = nsLine.substring(with: match.range(at: 1))
            var title = nsLine.substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Strip simple bold markdown wrappers if the model added them.
            if title.hasPrefix("**") && title.hasSuffix("**") && title.count > 4 {
                title = String(title.dropFirst(2).dropLast(2))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !title.isEmpty, let seconds = parseTimecode(timeString) else { continue }

            let clamped = duration > 0 ? min(seconds, max(0, duration - 0.5)) : seconds
            let bucket = Int(clamped.rounded())
            guard seenSeconds.insert(bucket).inserted else { continue }
            parsed.append(RecordingChapter(startTime: clamped, title: String(title.prefix(80))))
        }

        return parsed.sorted { $0.startTime < $1.startTime }
    }

    private static func parseTimecode(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2:
            let (m, s) = (parts[0], parts[1])
            guard m >= 0, (0..<60).contains(s) else { return nil }
            return TimeInterval(m * 60 + s)
        case 3:
            let (h, m, s) = (parts[0], parts[1], parts[2])
            guard h >= 0, (0..<60).contains(m), (0..<60).contains(s) else { return nil }
            return TimeInterval(h * 3600 + m * 60 + s)
        default:
            return nil
        }
    }
}
