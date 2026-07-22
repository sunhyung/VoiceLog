import SwiftUI
import VoiceLogCore

@main
struct VoiceLogApp: App {
    @State private var model = RecorderViewModel()
    /// Held at app level rather than per-window so the provider, key and prompt library are
    /// configured once, not once per recording that happens to be open.
    @State private var intelligence = IntelligenceViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, intelligence: intelligence)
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
            CommandGroup(replacing: .newItem) {}
        }
    }
}
