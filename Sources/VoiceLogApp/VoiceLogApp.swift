import SwiftUI
import VoiceLogCore

@main
struct VoiceLogApp: App {
    @State private var model = RecorderViewModel()
    /// Held at app level rather than per-window so the provider, key and prompt library are
    /// configured once, not once per recording that happens to be open.
    @State private var intelligence = IntelligenceViewModel()
    /// Built from the recorder so dictation uses whatever engine and language the app is set
    /// to, rather than keeping a second copy of those settings that can drift out of step.
    @State private var dictation: DictationController
    @State private var updater = UpdateController()
    @State private var meetingMonitor: MeetingMonitor
    @State private var calendar = CalendarService()

    init() {
        let model = RecorderViewModel()
        let intelligence = IntelligenceViewModel()
        let calendar = CalendarService()
        let meetingMonitor = MeetingMonitor { [weak model] in
            model?.phase.isRecordingOrPaused ?? false
        }
        model.onTranscriptionCompleted = { [weak model, weak intelligence] recording, hasDefaultTitle in
            guard let model, let intelligence else { return }
            await intelligence.runPostTranscriptionAutomation(
                for: recording, hasDefaultTitle: hasDefaultTitle, model: model)
        }
        model.calendarMeetingProvider = { [weak calendar] in
            calendar?.currentMeeting()
        }
        model.onPhaseChanged = { [weak meetingMonitor] phase in
            meetingMonitor?.recorderPhaseDidChange(isRecording: phase.isRecordingOrPaused)
        }
        meetingMonitor.onStartRecording = { [weak model] in
            await model?.startRecording()
        }
        _model = State(initialValue: model)
        _intelligence = State(initialValue: intelligence)
        _calendar = State(initialValue: calendar)
        _meetingMonitor = State(initialValue: meetingMonitor)
        _dictation = State(
            initialValue: DictationController {
                (model.transcriptionEngine, model.localeIdentifier, model.vocabulary)
            })
    }

    var body: some Scene {
        WindowGroup("VoiceLog", id: "main") {
            ContentView(
                model: model, intelligence: intelligence, dictation: dictation, updater: updater,
                meetingMonitor: meetingMonitor, calendar: calendar
            )
                .id(model.appLanguage)
                .environment(\.locale, model.appLanguage.effectiveLocale)
                .frame(minWidth: 860, minHeight: 560)
                .task {
                    await model.load()
                    // Fetch the speech and diarization bundles while the user is still
                    // setting up, not at the moment they stop a meeting.
                    await model.prepareModels()
                }
        }
        .windowToolbarStyle(.unified)
        // First launch opens at a size where the sidebar, transcript and AI panel all fit;
        // after that the system remembers. Resizing follows the content's own minimums.
        .defaultSize(width: 1100, height: 700)
        .windowResizability(.contentSize)
        .commands {
            AppCommands(model: model, updater: updater)
        }

        // Menu bar quick controls so the user can monitor elapsed time and start/pause/stop
        // recordings without bringing the main window to the front.
        MenuBarExtra {
            MenuBarPopoverView(model: model, meetingMonitor: meetingMonitor, calendar: calendar)
                .id(model.appLanguage)
                .environment(\.locale, model.appLanguage.effectiveLocale)
        } label: {
            MenuBarLabelView(model: model)
                .id(model.appLanguage)
        }
        .menuBarExtraStyle(.window)

        // Unified Settings window (⌘,): recording defaults, vocabulary, dictation/watch-folder
        // automation, and AI provider/prompts. Keeps the main sidebar calm and uncluttered.
        Settings {
            AppSettingsView(
                model: model, intelligence: intelligence, dictation: dictation, updater: updater,
                meetingMonitor: meetingMonitor, calendar: calendar
            )
                .id(model.appLanguage)
                .environment(\.locale, model.appLanguage.effectiveLocale)
        }
    }
}
