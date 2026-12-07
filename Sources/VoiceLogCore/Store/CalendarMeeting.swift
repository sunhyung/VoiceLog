import Foundation

/// A calendar event snapshot captured when a meeting recording begins.
public struct CalendarMeeting: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let attendees: [String]

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        attendees: [String] = []
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.attendees = attendees
    }

    public func isInProgress(at now: Date = Date()) -> Bool {
        startDate <= now && now <= endDate
    }
}

/// Pure matching and attendee-cleaning logic for calendar-assisted titles and speaker suggestions.
public enum CalendarMeetingMatcher {

    /// Returns currently active and upcoming meetings starting within `lookahead` (default 4h),
    /// ordered with in-progress meetings first and then by start date ascending.
    public static func upcomingMeetings(
        in events: [CalendarMeeting],
        at now: Date,
        lookahead: TimeInterval = 4 * 3600
    ) -> [CalendarMeeting] {
        let valid = events.filter {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.endDate > $0.startDate
                && $0.endDate > now
                && $0.startDate.timeIntervalSince(now) <= lookahead
        }
        return valid.sorted { lhs, rhs in
            let lhsActive = lhs.isInProgress(at: now)
            let rhsActive = rhs.isInProgress(at: now)
            if lhsActive != rhsActive { return lhsActive }
            if lhsActive && rhsActive {
                let durL = lhs.endDate.timeIntervalSince(lhs.startDate)
                let durR = rhs.endDate.timeIntervalSince(rhs.startDate)
                if abs(durL - durR) > 60 { return durL < durR }
            }
            return lhs.startDate < rhs.startDate
        }
    }

    /// Picks the single best upcoming/active meeting to surface in the sidebar/menu bar card.
    public static func nextMeeting(
        in events: [CalendarMeeting],
        at now: Date,
        lookahead: TimeInterval = 4 * 3600
    ) -> CalendarMeeting? {
        upcomingMeetings(in: events, at: now, lookahead: lookahead).first
    }

    /// Picks the best-matching calendar meeting for `now`:
    /// 1. Prefers an in-progress meeting (`startDate <= now <= endDate`); if multiple overlap,
    ///    chooses the shorter/more specific one, breaking ties by latest start.
    /// 2. Otherwise falls back to a meeting starting within `leadWindow` (default 10 min) or
    ///    one that ended within `tailWindow` (default 5 min).
    public static func activeMeeting(
        in events: [CalendarMeeting],
        at now: Date,
        leadWindow: TimeInterval = 10 * 60,
        tailWindow: TimeInterval = 5 * 60
    ) -> CalendarMeeting? {
        let valid = events.filter {
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.endDate > $0.startDate
        }
        guard !valid.isEmpty else { return nil }

        let inProgress = valid.filter { $0.startDate <= now && now <= $0.endDate }
        if !inProgress.isEmpty {
            return inProgress.min { a, b in
                let durA = a.endDate.timeIntervalSince(a.startDate)
                let durB = b.endDate.timeIntervalSince(b.startDate)
                if abs(durA - durB) > 60 {
                    return durA < durB
                }
                return a.startDate > b.startDate
            }
        }

        let upcoming = valid.filter {
            $0.startDate > now && $0.startDate.timeIntervalSince(now) <= leadWindow
        }
        if let soonest = upcoming.min(by: { $0.startDate < $1.startDate }) {
            return soonest
        }

        let justEnded = valid.filter {
            $0.endDate < now && now.timeIntervalSince($0.endDate) <= tailWindow
        }
        return justEnded.max(by: { $0.endDate < $1.endDate })
    }

    /// Cleans a calendar participant's display name or email into a concise speaker label.
    public static func cleanedAttendeeName(name: String?, email: String?) -> String? {
        if let rawName = name {
            var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !cleaned.isEmpty, !cleaned.contains("@") {
                return cleaned
            }
            // Some calendar invites put the email address into the name field.
            if cleaned.contains("@") {
                return displayNameFromEmail(cleaned)
            }
        }
        if let email {
            return displayNameFromEmail(email)
        }
        return nil
    }

    /// Deduplicates attendee names case-insensitively while preserving order.
    public static func deduplicatedAttendees(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func displayNameFromEmail(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("mailto:") {
            cleaned = String(cleaned.dropFirst("mailto:".count))
        }
        guard let at = cleaned.firstIndex(of: "@") else {
            return cleaned.isEmpty ? nil : cleaned
        }
        let domain = cleaned[cleaned.index(after: at)...].lowercased()
        // Skip Google/Outlook conference room resource addresses.
        if domain.contains("resource.calendar.google.com") || domain.contains("group.calendar.google.com") {
            return nil
        }
        let local = String(cleaned[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? nil : local
    }
}
