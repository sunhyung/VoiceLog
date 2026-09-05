import SwiftUI

/// The menu bar.
///
/// It was empty before this: the app replaced "New" with nothing and added no menus of its own,
/// so every feature lived in the sidebar, a toolbar, or a right-click. Three things were wrong
/// with that on macOS. The menu bar is where people look for a feature they cannot find; it is
/// the only place a keyboard shortcut announces itself, and this app had ⌃⌘S, ⇧⌘F and Space
/// that nothing advertised; and it is the route for anyone driving the app by keyboard or
/// VoiceOver rather than by mouse.
///
/// What is here is what the `Scene` can reach — the recorder, the library, and window chrome.
/// Playback, find-and-replace and export still live inside `TranscriptView`'s own state, so
/// they are not here yet; reaching them needs `FocusedValue` plumbing, which is a separate
/// change.
struct AppCommands: Commands {
    @Bindable var model: RecorderViewModel
    @Bindable var windowState: WindowState

    /// The same key `TranscriptView` uses, so the menu item and the toolbar button stay in
    /// step through `UserDefaults` without either one owning the other.
    @AppStorage("VoiceLog.showAIPanel") private var showsAIPanel = true

    var body: some Commands {
        // Nothing to create, so the stock "New" would only ever be dead weight.
        CommandGroup(replacing: .newItem) {}

        CommandGroup(after: .newItem) {
            Button("오디오·비디오 파일 가져오기…") {
                let urls = MediaImportPanel.chooseFiles()
                guard !urls.isEmpty else { return }
                Task { await model.importFiles(at: urls) }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(model.phase.isBusy)

            Button("링크에서 가져오기…") {
                windowState.isShowingURLPrompt = true
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(model.phase.isBusy || !model.isYouTubeToolAvailable)

            Divider()
        }

        CommandMenu("녹음") {
            Button(model.phase == .recording ? "녹음 중지" : "녹음 시작") {
                Task {
                    if model.phase == .recording {
                        await model.stopRecording()
                    } else {
                        await model.startRecording()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            // Busy means transcribing, which is neither recording nor ready to start.
            .disabled(model.phase.isBusy && model.phase != .recording)

            Divider()

            Button("현재 설정으로 다시 처리…") {
                guard let recording = model.selectedRecording else { return }
                Task { await model.reprocess(recording) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.selectedRecording == nil || model.phase.isBusy)

            Button("녹음 삭제") {
                guard let recording = model.selectedRecording else { return }
                Task { await model.delete(recording) }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model.selectedRecording == nil || model.phase.isBusy)
        }

        CommandGroup(after: .sidebar) {
            Button(windowState.isSidebarVisible ? "사이드바 숨기기" : "사이드바 보기") {
                windowState.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])

            Button(showsAIPanel ? "AI 패널 숨기기" : "AI 패널 보기") {
                showsAIPanel.toggle()
            }
            .keyboardShortcut("a", modifiers: [.control, .command])

            Divider()
        }
    }
}
