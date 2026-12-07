import Foundation

/// Filter controlling which recordings are eligible for a cross-meeting AI question.
public enum CrossMeetingScope: Hashable, Sendable {
    case all
    case recent(Int)
    case pinned
    case tag(String)
}

/// The selected source recordings and formatted multi-meeting prompt context.
public struct CrossMeetingSelection: Equatable, Sendable {
    public let recordings: [Recording]
    public let contextText: String

    public init(recordings: [Recording], contextText: String) {
        self.recordings = recordings
        self.contextText = contextText
    }
}

/// Selects and formats the most relevant excerpts across multiple recordings for a
/// cross-meeting AI question while staying comfortably within a model's context budget.
public enum CrossMeetingContext {

    public static let defaultCharacterLimit = 16_000

    /// System prompt for cross-meeting Q&A, citing meeting titles, dates, and timecodes.
    public static var systemPrompt: String {
        L10n.tr("prompt.crossMeeting.system")
    }

    public static func userPrompt(context: String, question: String) -> String {
        L10n.tr("prompt.crossMeeting.user", context, question)
    }

    /// Extracts meaningful search keywords from a user's question, stripping punctuation and
    /// common stop words in both Korean and English.
    public static func extractKeywords(from question: String) -> [String] {
        let stopWords: Set<String> = [
            // English
            "the", "and", "for", "that", "this", "with", "from", "have", "what", "when",
            "where", "which", "who", "how", "about", "into", "were", "was", "are", "did",
            "does", "our", "your", "their", "meeting", "meetings", "all", "any", "can", "please",
            // Korean
            "회의", "회의에서", "회의들", "내용", "관련", "정리", "정리해줘", "요약", "요약해줘",
            "알려줘", "모아줘", "무엇", "어떤", "있어", "있었어", "어떻게", "언제", "누가", "지난",
            "이번", "최근", "전체", "에서", "으로", "대한", "대해", "그리고", "그냥",
        ]

        let separators = CharacterSet.alphanumerics.inverted
        let tokens = question
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }

        var seen = Set<String>()
        var keywords: [String] = []
        for token in tokens {
            let key = token.lowercased()
            guard !stopWords.contains(key), seen.insert(key).inserted else { continue }
            keywords.append(token)
        }
        return keywords
    }

    /// Filters recordings by `scope`, ranks them against `question`, and packs matching
    /// summaries and transcript excerpts up to `characterLimit`.
    public static func build(
        question: String,
        recordings: [Recording],
        scope: CrossMeetingScope = .all,
        characterLimit: Int = defaultCharacterLimit
    ) -> CrossMeetingSelection {
        let scoped = filter(recordings, by: scope)
            .filter { !$0.segments.isEmpty || !($0.notes ?? []).isEmpty || $0.hasUserMemo }
        guard !scoped.isEmpty else {
            return CrossMeetingSelection(recordings: [], contextText: "")
        }

        let keywords = extractKeywords(from: question)

        struct Ranked {
            let recording: Recording
            let score: Int
            let matchedSegments: [TranscriptSegment]
            let matchedNotes: [IntelligenceNote]
        }

        let ranked: [Ranked] = scoped.map { rec in
            if keywords.isEmpty {
                return Ranked(
                    recording: rec,
                    score: 0,
                    matchedSegments: Array(rec.segments.prefix(6)),
                    matchedNotes: Array((rec.notes ?? []).prefix(1)))
            }

            var score = 0
            for kw in keywords {
                if rec.title.localizedCaseInsensitiveContains(kw) { score += 6 }
                if rec.tagList.contains(where: { $0.localizedCaseInsensitiveContains(kw) }) {
                    score += 5
                }
                if rec.speakers.contains(where: { $0.displayName.localizedCaseInsensitiveContains(kw) }) {
                    score += 4
                }
                if rec.hasUserMemo, rec.trimmedUserMemo.localizedCaseInsensitiveContains(kw) {
                    score += 5
                }
            }

            let matchedNotes = (rec.notes ?? []).filter { note in
                keywords.contains { kw in
                    note.promptTitle.localizedCaseInsensitiveContains(kw)
                        || note.text.localizedCaseInsensitiveContains(kw)
                }
            }
            score += matchedNotes.count * 4

            let scoredSegments: [(TranscriptSegment, Int)] = rec.segments.compactMap { seg in
                let hits = keywords.filter { seg.text.localizedCaseInsensitiveContains($0) }.count
                return hits > 0 ? (seg, hits) : nil
            }
            score += scoredSegments.reduce(0) { $0 + $1.1 * 2 }

            // Preserve chronological order among top matching segments.
            let topIDs = Set(
                scoredSegments
                    .sorted { $0.1 > $1.1 }
                    .prefix(8)
                    .map(\.0.id))
            let matchedSegments = rec.segments.filter { topIDs.contains($0.id) }

            return Ranked(
                recording: rec,
                score: score,
                matchedSegments: matchedSegments,
                matchedNotes: Array(matchedNotes.prefix(2)))
        }

        let hasKeywordHits = ranked.contains { $0.score > 0 }
        let ordered: [Ranked]
        if hasKeywordHits {
            ordered = ranked
                .filter { $0.score > 0 }
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score { return lhs.score > rhs.score }
                    return lhs.recording.createdAt > rhs.recording.createdAt
                }
        } else {
            // Broad question (e.g. "summarize my recent meetings"): use newest recordings.
            ordered = ranked
                .sorted { $0.recording.createdAt > $1.recording.createdAt }
                .prefix(8)
                .map { item in
                    Ranked(
                        recording: item.recording,
                        score: 0,
                        matchedSegments: Array(item.recording.segments.prefix(6)),
                        matchedNotes: Array((item.recording.notes ?? []).prefix(1)))
                }
        }

        var selectedRecordings: [Recording] = []
        var blocks: [String] = []
        var totalChars = 0
        let budget = max(500, characterLimit)

        for item in ordered {
            let block = formatBlock(
                recording: item.recording,
                notes: item.matchedNotes.isEmpty
                    ? Array((item.recording.notes ?? []).prefix(1))
                    : item.matchedNotes,
                segments: item.matchedSegments.isEmpty
                    ? Array(item.recording.segments.prefix(4))
                    : item.matchedSegments)

            let addition = blocks.isEmpty ? block.count : block.count + 2
            if !blocks.isEmpty, totalChars + addition > budget {
                break
            }
            blocks.append(String(block.prefix(budget - totalChars)))
            totalChars += addition
            selectedRecordings.append(item.recording)
        }

        return CrossMeetingSelection(
            recordings: selectedRecordings,
            contextText: blocks.joined(separator: "\n\n"))
    }

    // MARK: - Private

    private static func filter(_ recordings: [Recording], by scope: CrossMeetingScope) -> [Recording]
    {
        let newestFirst = recordings.sorted { $0.createdAt > $1.createdAt }
        switch scope {
        case .all:
            return newestFirst
        case .recent(let count):
            return Array(newestFirst.prefix(max(1, count)))
        case .pinned:
            return newestFirst.filter(\.pinned)
        case .tag(let tag):
            return RecordingSearch.filter(newestFirst, query: "", tag: tag)
        }
    }

    private static func formatBlock(
        recording: Recording,
        notes: [IntelligenceNote],
        segments: [TranscriptSegment]
    ) -> String {
        var lines: [String] = []
        let header = TranscriptPrompt.header(for: recording)
        lines.append("=== \(header) ===")
        if !recording.tagList.isEmpty {
            lines.append("Tags: " + recording.tagList.map { "#\($0)" }.joined(separator: " "))
        }
        if recording.hasUserMemo {
            let memoSnippet = String(recording.trimmedUserMemo.prefix(800))
            lines.append("[\(L10n.tr("내 메모"))]\n\(memoSnippet)")
        }
        for note in notes {
            let snippet = String(note.text.prefix(1200))
            lines.append("[\(note.promptTitle)]\n\(snippet)")
        }
        if !segments.isEmpty {
            for seg in segments {
                let speaker = recording.displayName(forSpeakerID: seg.speakerID)
                let tc = TranscriptPrompt.timecode(seg.range.start)
                lines.append("[\(tc)] \(speaker): \(seg.text)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
