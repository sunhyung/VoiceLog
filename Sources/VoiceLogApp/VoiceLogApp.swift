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

    init() {
        let model = RecorderViewModel()
        _model = State(initialValue: model)
        _dictation = State(
            initialValue: DictationController {
                (model.transcriptionEngine, model.localeIdentifier, model.vocabulary)
            })
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, intelligence: intelligence, dictation: dictation)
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
            AppCommands(model: model)
        }

        // AI provider, key, and prompt library. Also reachable from the AI panel's gear
        // button as a sheet; this is the discoverable front door (⌘,) that macOS users
        // reach for without needing a recording selected first.
        Settings {
            AISettingsView(intelligence: intelligence, showsDoneButton: false)
        }
    }
}
