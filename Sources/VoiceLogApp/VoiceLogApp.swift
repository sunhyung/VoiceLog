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
    /// Sidebar and sheet state, owned here so the menu bar can reach it — see ``AppCommands``.
    @State private var windowState = WindowState()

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
            ContentView(
                model: model, intelligence: intelligence, dictation: dictation,
                windowState: windowState)
                .frame(minWidth: 860, minHeight: 560)
                .task {
                    await model.load()
                    // Fetch the speech and diarization bundles while the user is still
                    // setting up, not at the moment they stop a meeting.
                    await model.prepareModels()
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            AppCommands(model: model, windowState: windowState)
        }
    }
}
