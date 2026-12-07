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
                    Task {
                        let granted = await requestAccess()
                        if granted {
                            refreshUpcomingMeeting()
                            startPolling()
                        }
                    }
                } else if accessState == .authorized {
                    refreshUpcomingMeeting()
                    startPolling()
                }
            } else {
                stopPolling()
                upcomingMeeting = nil
            }
        }
    }

    private(set) var accessState: AccessState = .notDetermined
    /// Next active or upcoming meeting within the next 4 hours, shown as a 1-click card in
    /// the sidebar and menu bar popover.
    private(set) var upcomingMeeting: CalendarMeeting?

    private let eventStore = EKEventStore()
    private var pollTask: Task<Void, Never>?
    private let log = Logger(subsystem: "app.voicelog", category: "CalendarService")

    private static let enabledDefaultsKey = "VoiceLog.calendarIntegrationEnabled"

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        refreshAuthorizationStatus()
        if isEnabled && accessState == .authorized {
            refreshUpcomingMeeting()
            startPolling()
        }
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
        if isEnabled && accessState == .authorized {
            refreshUpcomingMeeting()
            startPolling()
        } else {
            stopPolling()
            upcomingMeeting = nil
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

    /// Refreshes `upcomingMeeting` from macOS Calendar (active or starting within 4 hours).
    func refreshUpcomingMeeting(at now: Date = Date()) {
        guard isEnabled, accessState == .authorized else {
            upcomingMeeting = nil
            return
        }
        let candidates = fetchMeetings(
            from: now.addingTimeInterval(-3600),
            to: now.addingTimeInterval(4 * 3600))
        upcomingMeeting = CalendarMeetingMatcher.nextMeeting(in: candidates, at: now)
    }

    /// Returns the best matching calendar meeting around `now`, or `nil` when disabled,
    /// unauthorized, or no event is active/imminent.
    func currentMeeting(at now: Date = Date()) -> CalendarMeeting? {
        guard isEnabled else { return nil }
        refreshAuthorizationStatus()
        guard accessState == .authorized else { return nil }

        let candidates = fetchMeetings(
            from: now.addingTimeInterval(-3600),
            to: now.addingTimeInterval(3600))
        return CalendarMeetingMatcher.activeMeeting(in: candidates, at: now)
    }

    // MARK: - Private

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.refreshUpcomingMeeting()
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func fetchMeetings(from windowStart: Date, to windowEnd: Date) -> [CalendarMeeting] {
        let predicate = eventStore.predicateForEvents(
            withStart: windowStart, end: windowEnd, calendars: nil)
        let events = eventStore.events(matching: predicate)

        return events.compactMap { event in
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
    }
}
