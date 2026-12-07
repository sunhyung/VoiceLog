import AppKit
import EventKit
import Foundation
import Observation
import OSLog
import VoiceLogCore

/// Opt-in macOS Calendar integration via EventKit.
///
/// Reads the currently active or imminent meeting when a recording starts so VoiceLog can
/// automatically name the recording and offer attendee names as one-click speaker suggestions.
/// Never prompts for Calendar permission unless the user enables the toggle in Settings.
@MainActor
@Observable
final class CalendarService {

    enum AccessState: Equatable {
        case notDetermined
        case authorized
        case denied
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledDefaultsKey)
            if isEnabled {
                refreshAuthorizationStatus()
                if accessState == .notDetermined {
                    Task { _ = await requestAccess() }
                }
            }
        }
    }

    private(set) var accessState: AccessState = .notDetermined

    private let eventStore = EKEventStore()
    private let log = Logger(subsystem: "app.voicelog", category: "CalendarService")

    private static let enabledDefaultsKey = "VoiceLog.calendarIntegrationEnabled"

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        refreshAuthorizationStatus()
    }

    func refreshAuthorizationStatus() {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess:
            accessState = .authorized
        case .notDetermined:
            accessState = .notDetermined
        case .denied, .restricted, .writeOnly:
            accessState = .denied
        @unknown default:
            accessState = .denied
        }
    }

    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted = try await eventStore.requestFullAccessToEvents()
            refreshAuthorizationStatus()
            return granted
        } catch {
            log.warning("Calendar access request failed: \(error.localizedDescription)")
            refreshAuthorizationStatus()
            return false
        }
    }

    func openCalendarPrivacySettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Returns the best matching calendar meeting around `now`, or `nil` when disabled,
    /// unauthorized, or no event is active/imminent.
    func currentMeeting(at now: Date = Date()) -> CalendarMeeting? {
        guard isEnabled else { return nil }
        refreshAuthorizationStatus()
        guard accessState == .authorized else { return nil }

        let windowStart = now.addingTimeInterval(-3600)
        let windowEnd = now.addingTimeInterval(3600)
        let predicate = eventStore.predicateForEvents(
            withStart: windowStart, end: windowEnd, calendars: nil)
        let events = eventStore.events(matching: predicate)

        let candidates: [CalendarMeeting] = events.compactMap { event in
            guard !event.isAllDay else { return nil }
            let title = (event.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }

            // Skip meetings the user explicitly declined.
            if let attendees = event.attendees,
                attendees.contains(where: {
                    $0.isCurrentUser && $0.participantStatus == .declined
                })
            {
                return nil
            }

            let rawNames: [String] = (event.attendees ?? []).compactMap { participant in
                guard !participant.isCurrentUser else { return nil }
                guard participant.participantType == .person
                    || participant.participantType == .unknown
                else { return nil }
                let email = participant.url.absoluteString
                    .replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
                return CalendarMeetingMatcher.cleanedAttendeeName(
                    name: participant.name, email: email)
            }

            return CalendarMeeting(
                id: event.eventIdentifier ?? UUID().uuidString,
                title: title,
                startDate: event.startDate,
                endDate: event.endDate,
                attendees: CalendarMeetingMatcher.deduplicatedAttendees(rawNames))
        }

        return CalendarMeetingMatcher.activeMeeting(in: candidates, at: now)
    }
}
