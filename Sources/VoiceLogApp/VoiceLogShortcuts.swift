import AppIntents
import Foundation
import VoiceLogCore

extension Notification.Name {
    static let voiceLogShortcutStartRecording = Notification.Name(
        "app.voicelog.shortcut.startRecording")
    static let voiceLogShortcutStopRecording = Notification.Name(
        "app.voicelog.shortcut.stopRecording")
}

/// Starts a live VoiceLog recording from macOS Shortcuts, Siri, or Spotlight.
struct StartVoiceLogRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start VoiceLog Recording"
    static let description = IntentDescription(
        "Opens VoiceLog and starts recording using your current meeting mode.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        NotificationCenter.default.post(name: .voiceLogShortcutStartRecording, object: nil)
        return .result(dialog: IntentDialog(stringLiteral: L10n.tr("shortcut.start.dialog")))
    }
}

/// Stops the active VoiceLog recording and begins offline transcription.
struct StopVoiceLogRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop VoiceLog Recording"
    static let description = IntentDescription(
        "Stops the active VoiceLog recording and starts transcription.")
    static let openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        NotificationCenter.default.post(name: .voiceLogShortcutStopRecording, object: nil)
        return .result(dialog: IntentDialog(stringLiteral: L10n.tr("shortcut.stop.dialog")))
    }
}

/// Reads the most recent meeting's title, AI summary (or transcript opening), and open action
/// items directly from VoiceLog's local store for use in macOS Shortcuts pipelines.
struct GetLatestMeetingSummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Latest Meeting Summary"
    static let description = IntentDescription(
        "Returns the title, latest AI summary, and open action items from your most recent VoiceLog recording."
    )
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = RecordingStore()
        let recordings = try await store.list()
        guard let latest = recordings.first else {
            return .result(value: L10n.tr("저장된 녹음이 없습니다"))
        }

        var parts: [String] = []
        let dateStr = latest.createdAt.formatted(date: .abbreviated, time: .shortened)
        parts.append("\(latest.title) (\(dateStr))")

        if let note = (latest.notes ?? []).first {
            parts.append(note.text)
        } else if !latest.segments.isEmpty {
            let preview = latest.segments.prefix(6).map {
                "\(latest.displayName(forSpeakerID: $0.speakerID)): \($0.text)"
            }.joined(separator: "\n")
            parts.append(preview)
        }

        let openTasks = latest.actionItemList.filter { !$0.isCompleted }
        if !openTasks.isEmpty {
            let taskLines = openTasks.map { item -> String in
                if let owner = item.owner, !owner.isEmpty {
                    return "- [ ] [\(owner)] \(item.text)"
                }
                return "- [ ] \(item.text)"
            }.joined(separator: "\n")
            parts.append(taskLines)
        }

        return .result(value: parts.joined(separator: "\n\n"))
    }
}

/// Searches saved VoiceLog meetings by keyword and returns matching titles and snippets.
struct SearchVoiceLogMeetingsIntent: AppIntent {
    static let title: LocalizedStringResource = "Search VoiceLog Meetings"
    static let description = IntentDescription(
        "Searches your local VoiceLog library by keyword and returns matching meetings.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Query")
    var query: String

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = RecordingStore()
        let all = try await store.list()
        let matches = RecordingSearch.filter(all, query: query)
        guard !matches.isEmpty else {
            return .result(value: L10n.tr("일치하는 녹음이 없습니다"))
        }

        let lines = matches.prefix(5).map { rec -> String in
            let dateStr = rec.createdAt.formatted(date: .abbreviated, time: .omitted)
            let hitIDs = RecordingSearch.matchingSegmentIDs(in: rec, query: query)
            let snippet =
                rec.segments.first(where: { hitIDs.contains($0.id) })?.text
                ?? (rec.notes?.first?.text.prefix(120).description ?? "")
            return "• \(rec.title) (\(dateStr)): \(snippet)"
        }
        return .result(value: lines.joined(separator: "\n"))
    }
}

struct VoiceLogShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartVoiceLogRecordingIntent(),
            phrases: [
                "Start recording in \(.applicationName)",
                "Record a meeting with \(.applicationName)",
            ],
            shortTitle: "Start Recording",
            systemImageName: "mic.fill")
        AppShortcut(
            intent: StopVoiceLogRecordingIntent(),
            phrases: [
                "Stop recording in \(.applicationName)"
            ],
            shortTitle: "Stop Recording",
            systemImageName: "stop.fill")
        AppShortcut(
            intent: GetLatestMeetingSummaryIntent(),
            phrases: [
                "Get latest meeting summary from \(.applicationName)"
            ],
            shortTitle: "Latest Meeting Summary",
            systemImageName: "doc.text")
    }
}
