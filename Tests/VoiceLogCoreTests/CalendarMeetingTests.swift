import Foundation
import Testing

@testable import VoiceLogCore

@Suite("CalendarMeeting")
struct CalendarMeetingTests {

    private let base = Date(timeIntervalSince1970: 1_750_000_000)

    @Test("Prefers in-progress meeting over upcoming or recently ended meetings")
    func prefersInProgressMeeting() {
        let ongoing = CalendarMeeting(
            id: "1", title: "Weekly Sync",
            startDate: base.addingTimeInterval(-600),
            endDate: base.addingTimeInterval(1200))
        let upcoming = CalendarMeeting(
            id: "2", title: "Design Review",
            startDate: base.addingTimeInterval(180),
            endDate: base.addingTimeInterval(1980))

        let chosen = CalendarMeetingMatcher.activeMeeting(in: [upcoming, ongoing], at: base)
        #expect(chosen?.id == "1")
    }

    @Test("Prefers shorter, more specific meeting when two overlap")
    func prefersShorterOverlappingMeeting() {
        let allAfternoonBlock = CalendarMeeting(
            id: "block", title: "Focus Block",
            startDate: base.addingTimeInterval(-1800),
            endDate: base.addingTimeInterval(7200))
        let standup = CalendarMeeting(
            id: "standup", title: "1:1 with Minjun",
            startDate: base.addingTimeInterval(-300),
            endDate: base.addingTimeInterval(1500))

        let chosen = CalendarMeetingMatcher.activeMeeting(
            in: [allAfternoonBlock, standup], at: base)
        #expect(chosen?.id == "standup")
    }

    @Test("Matches upcoming meeting within lead window and ignores far-future ones")
    func matchesLeadAndTailWindows() {
        let soon = CalendarMeeting(
            id: "soon", title: "Sprint Planning",
            startDate: base.addingTimeInterval(5 * 60),
            endDate: base.addingTimeInterval(35 * 60))
        let far = CalendarMeeting(
            id: "far", title: "Evening Catchup",
            startDate: base.addingTimeInterval(40 * 60),
            endDate: base.addingTimeInterval(70 * 60))

        #expect(CalendarMeetingMatcher.activeMeeting(in: [far, soon], at: base)?.id == "soon")
        #expect(CalendarMeetingMatcher.activeMeeting(in: [far], at: base) == nil)

        let justEnded = CalendarMeeting(
            id: "ended", title: "Quick Huddle",
            startDate: base.addingTimeInterval(-20 * 60),
            endDate: base.addingTimeInterval(-2 * 60))
        #expect(CalendarMeetingMatcher.activeMeeting(in: [justEnded], at: base)?.id == "ended")
    }

    @Test("Ignores events with blank titles or invalid durations")
    func ignoresInvalidEvents() {
        let blank = CalendarMeeting(
            id: "blank", title: "   ",
            startDate: base.addingTimeInterval(-60),
            endDate: base.addingTimeInterval(600))
        let zeroLength = CalendarMeeting(
            id: "zero", title: "Reminder",
            startDate: base,
            endDate: base)

        #expect(CalendarMeetingMatcher.activeMeeting(in: [blank, zeroLength], at: base) == nil)
    }

    @Test("Cleans attendee display names, emails, and skips conference room resources")
    func cleansAttendeeNames() {
        #expect(
            CalendarMeetingMatcher.cleanedAttendeeName(name: "  \"Kim Minjun\" ", email: nil)
                == "Kim Minjun")
        #expect(
            CalendarMeetingMatcher.cleanedAttendeeName(
                name: nil, email: "mailto:seoyeon@example.com") == "seoyeon")
        #expect(
            CalendarMeetingMatcher.cleanedAttendeeName(
                name: "alex@company.com", email: "alex@company.com") == "alex")
        // Google Calendar resource rooms must be skipped
        #expect(
            CalendarMeetingMatcher.cleanedAttendeeName(
                name: nil, email: "c_12345@resource.calendar.google.com") == nil)
        #expect(
            CalendarMeetingMatcher.cleanedAttendeeName(
                name: "team@group.calendar.google.com", email: nil) == nil)
    }

    @Test("Deduplicates attendees case-insensitively while preserving order")
    func deduplicatesAttendees() {
        let deduped = CalendarMeetingMatcher.deduplicatedAttendees([
            "Alice", "  bob ", "alice", "", "Charlie", "BOB",
        ])
        #expect(deduped == ["Alice", "bob", "Charlie"])
    }

    @Test("Recording.suggestedSpeakers preserves backwards compatibility with legacy JSON")
    func recordingSuggestedSpeakersCodable() throws {
        var rec = Recording(
            title: "Product Sync",
            duration: 120,
            localeIdentifier: "ko-KR",
            suggestedSpeakers: ["Minjun", "Seoyeon"])
        let data = try JSONEncoder().encode(rec)
        let decoded = try JSONDecoder().decode(Recording.self, from: data)
        #expect(decoded.suggestedSpeakers == ["Minjun", "Seoyeon"])

        // Legacy recordings without suggestedSpeakers decode cleanly as nil
        rec.suggestedSpeakers = nil
        let legacyData = try JSONEncoder().encode(rec)
        let legacyDecoded = try JSONDecoder().decode(Recording.self, from: legacyData)
        #expect(legacyDecoded.suggestedSpeakers == nil)
    }
}
