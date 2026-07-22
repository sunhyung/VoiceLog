import SwiftUI
import VoiceLogCore

@main
struct VoiceLogApp: App {
    @State private var model = RecorderViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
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
