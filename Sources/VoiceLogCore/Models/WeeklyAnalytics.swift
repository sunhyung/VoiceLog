import Foundation

/// Aggregated meeting metrics over a rolling window (e.g. last 7 or 30 days) plus a prompt
/// builder for 1-click AI weekly status reports.
public struct WeeklyAnalytics: Equatable, Sendable {

    public struct DailyBucket: Identifiable, Equatable, Sendable {
        public let id: Date
        public let date: Date
        public let label: String
        public let meetingCount: Int
        public let totalDuration: TimeInterval
    }

    public struct CollaboratorStat: Identifiable, Equatable, Sendable {
        public var id: String { name.lowercased() }
        public let name: String
        public let meetingCount: Int
    }

    public let days: Int
    public let recordings: [Recording]
    public let totalDuration: TimeInterval
    public let openActionItems: Int
    public let completedActionItems: Int
    public let dailyBuckets: [DailyBucket]
    public let topCollaborators: [CollaboratorStat]

    public var meetingCount: Int { recordings.count }
    public var averageDuration: TimeInterval {
        meetingCount > 0 ? totalDuration / Double(meetingCount) : 0
    }

    public static func compute(
        recordings: [Recording],
        days: Int = 7,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> WeeklyAnalytics {
        let span = max(1, days)
        let startOfToday = calendar.startOfDay(for: now)
        let windowStart =
            calendar.date(byAdding: .day, value: -(span - 1), to: startOfToday)
            ?? now.addingTimeInterval(-TimeInterval(span) * 86_400)

        let inWindow = recordings
            .filter { $0.createdAt >= windowStart && $0.createdAt <= now.addingTimeInterval(3600) }
            .sorted { $0.createdAt > $1.createdAt }

        let totalDuration = inWindow.reduce(0) { $0 + max(0, $1.duration) }

        var openActions = 0
        var completedActions = 0
        var collaboratorCounts: [String: (display: String, count: Int)] = [:]

        for rec in inWindow {
            for item in rec.actionItemList {
                if item.isCompleted { completedActions += 1 } else { openActions += 1 }
            }
            var seenInMeeting = Set<String>()
            for speaker in rec.speakers {
                guard speaker.id != Speaker.localUserID else { continue }
                let trimmed = speaker.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count >= 2 else { continue }
                let key = trimmed.lowercased()
                if seenInMeeting.insert(key).inserted {
                    let prev = collaboratorCounts[key]?.count ?? 0
                    collaboratorCounts[key] = (trimmed, prev + 1)
                }
            }
        }

        // Daily buckets for the last `min(span, 7)` days (or grouped evenly by day).
        let bucketCount = min(span, 7)
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = L10n.activeLocale
        weekdayFormatter.dateFormat = "E"

        var buckets: [DailyBucket] = []
        for offset in stride(from: bucketCount - 1, through: 0, by: -1) {
            let dayStart = calendar.date(byAdding: .day, value: -offset, to: startOfToday) ?? startOfToday
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            let dayRecs = inWindow.filter { $0.createdAt >= dayStart && $0.createdAt < dayEnd }
            let dur = dayRecs.reduce(0) { $0 + max(0, $1.duration) }
            buckets.append(
                DailyBucket(
                    id: dayStart,
                    date: dayStart,
                    label: weekdayFormatter.string(from: dayStart),
                    meetingCount: dayRecs.count,
                    totalDuration: dur))
        }

        let topCollaborators = collaboratorCounts.values
            .map { CollaboratorStat(name: $0.display, meetingCount: $0.count) }
            .sorted { lhs, rhs in
                if lhs.meetingCount != rhs.meetingCount {
                    return lhs.meetingCount > rhs.meetingCount
                }
                return lhs.name < rhs.name
            }
            .prefix(6)

        return WeeklyAnalytics(
            days: span,
            recordings: inWindow,
            totalDuration: totalDuration,
            openActionItems: openActions,
            completedActionItems: completedActions,
            dailyBuckets: buckets,
            topCollaborators: Array(topCollaborators))
    }

    public static var reportSystemPrompt: String {
        L10n.tr("prompt.weeklyReport.system")
    }

    /// Builds a grounded prompt containing summaries, memos, and action items from meetings in
    /// this window so the configured LLM can draft a clean weekly status report.
    public func reportUserPrompt(characterLimit: Int = 12_000) -> String? {
        guard !recordings.isEmpty else { return nil }
        var blocks: [String] = []
        var used = 0
        let budget = max(1_500, characterLimit)

        for rec in recordings {
            let dateStr = rec.createdAt.formatted(date: .abbreviated, time: .shortened)
            var lines: [String] = ["## \(rec.title) (\(dateStr))"]

            if let note = (rec.notes ?? []).first {
                lines.append(String(note.text.prefix(900)))
            } else if rec.hasUserMemo {
                lines.append(String(rec.trimmedUserMemo.prefix(600)))
            } else if !rec.segments.isEmpty {
                let excerpt = rec.segments.prefix(10).map {
                    "\(rec.displayName(forSpeakerID: $0.speakerID)): \($0.text)"
                }.joined(separator: "\n")
                lines.append(String(excerpt.prefix(700)))
            }

            if !rec.actionItemList.isEmpty {
                let taskLines = rec.actionItemList.prefix(8).map { item -> String in
                    let mark = item.isCompleted ? "[x]" : "[ ]"
                    let owner = item.owner.map { "[\($0)] " } ?? ""
                    return "- \(mark) \(owner)\(item.text)"
                }.joined(separator: "\n")
                lines.append(taskLines)
            }

            let block = lines.joined(separator: "\n")
            if used + block.count > budget && !blocks.isEmpty { break }
            blocks.append(block)
            used += block.count + 2
        }

        guard !blocks.isEmpty else { return nil }
        return L10n.tr("prompt.weeklyReport.user", days) + "\n\n" + blocks.joined(separator: "\n\n")
    }
}
