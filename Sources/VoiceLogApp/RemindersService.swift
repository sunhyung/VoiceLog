import AppKit
import EventKit
import Foundation
import Observation
import OSLog
import VoiceLogCore

/// Opt-in Apple Reminders integration via EventKit.
///
/// Never requests permission on launch — access is only requested the first time the user
/// explicitly clicks "Send to Reminders" on an action item.
@MainActor
@Observable
final class RemindersService {

    enum AccessState: Equatable {
        case notDetermined
        case authorized
        case denied
    }

    private(set) var accessState: AccessState = .notDetermined
    var lastError: String?

    private let eventStore = EKEventStore()
    private let log = Logger(subsystem: "app.voicelog", category: "RemindersService")

    init() {
        refreshAuthorizationStatus()
    }

    func refreshAuthorizationStatus() {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        switch status {
        case .fullAccess, .writeOnly:
            accessState = .authorized
        case .notDetermined:
            accessState = .notDetermined
        case .denied, .restricted:
            accessState = .denied
        @unknown default:
            accessState = .denied
        }
    }

    @discardableResult
    func requestAccess() async -> Bool {
        do {
            let granted = try await eventStore.requestFullAccessToReminders()
            refreshAuthorizationStatus()
            return granted
        } catch {
            log.warning("Reminders access request failed: \(error.localizedDescription)")
            refreshAuthorizationStatus()
            lastError = error.localizedDescription
            return false
        }
    }

    func openRemindersPrivacySettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Creates an Apple Reminder in the user's default list for `item`.
    @discardableResult
    func sendToReminders(
        item: ActionItem,
        meetingTitle: String,
        meetingDate: Date
    ) async -> Bool {
        lastError = nil
        refreshAuthorizationStatus()

        if accessState == .notDetermined {
            let granted = await requestAccess()
            if !granted {
                lastError = L10n.tr("reminders.error.denied")
                return false
            }
        } else if accessState == .denied {
            lastError = L10n.tr("reminders.error.denied")
            return false
        }

        guard let calendar = eventStore.defaultCalendarForNewReminders() else {
            lastError = L10n.tr("reminders.error.noDefaultList")
            return false
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = calendar
        if let owner = item.owner, !owner.isEmpty {
            reminder.title = "[\(owner)] \(item.text)"
        } else {
            reminder.title = item.text
        }

        let dateLabel = meetingDate.formatted(date: .abbreviated, time: .shortened)
        var noteLines = [L10n.tr("reminders.note.source", meetingTitle, dateLabel)]
        if let due = item.dueDateText, !due.isEmpty {
            noteLines.append(L10n.tr("reminders.note.due", due))
        }
        reminder.notes = noteLines.joined(separator: "\n")
        reminder.isCompleted = item.isCompleted

        do {
            try eventStore.save(reminder, commit: true)
            NSSound(named: "Tink")?.play()
            return true
        } catch {
            log.error("Failed to save reminder: \(error.localizedDescription)")
            lastError = error.localizedDescription
            return false
        }
    }
}
