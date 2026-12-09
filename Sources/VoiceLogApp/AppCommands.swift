import SwiftUI
import VoiceLogCore

/// The menu bar.
///
/// It was empty before this: the app replaced "New" with nothing and added no menus of its own,
/// so every feature lived in the sidebar, a toolbar, or a right-click. Three things were wrong
/// with that on macOS. The menu bar is where people look for a feature they cannot find; it is
/// the only place a keyboard shortcut announces itself, and this app had ⌃⌘S, ⇧⌘F and Space
/// that nothing advertised; and it is the route for anyone driving the app by keyboard or
/// VoiceOver rather than by mouse.
///
/// Window chrome comes from the focused window's ``WindowState`` (see `focusedSceneValue` in
/// `ContentView`), so each window keeps its own sidebar state and sheets. The recorder model
/// is shared — there is one library — but which window is showing what is per-window.
///
/// What is here is what the `Scene` can reach — the recorder, the library, and window chrome.
/// Playback, find-and-replace and export still live inside `TranscriptView`'s own state, so
/// they are not here yet; reaching them needs `FocusedValue` plumbing, which is a separate
/// change.
struct AppCommands: Commands {
    @Bindable var model: RecorderViewModel
    @Bindable var updater: UpdateController
    @FocusedValue(\.windowState) private var windowState: WindowState?

    /// The same key `TranscriptView` uses, so the menu item and the toolbar button stay in
    /// step through `UserDefaults` without either one owning the other.
    @AppStorage("VoiceLog.showAIPanel") private var showsAIPanel = true

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L10n.tr("업데이트 확인…")) {
                updater.checkForUpdates()
            }
        }

        // Nothing to create, so the stock "New" would only ever be dead weight.
        CommandGroup(replacing: .newItem) {}

        CommandGroup(after: .newItem) {
            Button(L10n.tr("오디오·비디오 파일 가져오기…")) {
                let urls = MediaImportPanel.chooseFiles()
                guard !urls.isEmpty else { return }
                Task { await model.importFiles(at: urls) }
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(model.phase.isBusy)

            Button(L10n.tr("Apple 음성 메모에서 가져오기…")) {
                windowState?.isShowingVoiceMemos = true
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(model.phase.isBusy || windowState == nil)

            Button(L10n.tr("링크에서 가져오기…")) {
                windowState?.showURLPrompt()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(model.phase.isBusy || !model.isYouTubeToolAvailable || windowState == nil)

            Divider()
        }

        CommandMenu(L10n.tr("녹음")) {
            Button(model.phase.isRecordingOrPaused ? L10n.tr("녹음 중지") : L10n.tr("녹음 시작")) {
                Task {
                    if model.phase.isRecordingOrPaused {
                        await model.stopRecording()
                    } else {
                        await model.startRecording()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            // Busy means transcribing, which is neither recording nor ready to start.
            .disabled(model.phase.isBusy && !model.phase.isRecordingOrPaused)

            Button(model.phase == .paused ? L10n.tr("녹음 재개") : L10n.tr("녹음 일시정지")) {
                Task { await model.togglePause() }
            }
            .keyboardShortcut("r", modifiers: [.option, .command])
            .disabled(!model.phase.isRecordingOrPaused)

            Button(L10n.tr("현재 위치 북마크 추가")) {
                model.addLiveBookmark()
            }
            .keyboardShortcut("m", modifiers: .command)
            .disabled(!model.phase.isRecordingOrPaused)

            Divider()

            Button(L10n.tr("undo.transcript")) {
                guard let rec = model.selectedRecording else { return }
                Task { await model.undoTranscriptEdit(for: rec) }
            }
            .keyboardShortcut("z", modifiers: [.option, .command])
            .disabled(model.selectedRecording.map { !model.canUndo(for: $0) } ?? true)

            Button(L10n.tr("redo.transcript")) {
                guard let rec = model.selectedRecording else { return }
                Task { await model.redoTranscriptEdit(for: rec) }
            }
            .keyboardShortcut("z", modifiers: [.option, .shift, .command])
            .disabled(model.selectedRecording.map { !model.canRedo(for: $0) } ?? true)

            Divider()

            Button(L10n.tr("현재 설정으로 다시 처리…")) {
                windowState?.isConfirmingReprocess = true
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(model.selectedRecording == nil || model.phase.isBusy || windowState == nil)

            Button(L10n.tr("녹음 삭제")) {
                guard let recording = model.selectedRecording else { return }
                windowState?.pendingDeleteRecording = recording
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model.selectedRecording == nil || model.phase.isBusy || windowState == nil)
        }

        CommandGroup(after: .sidebar) {
            Button(
                (windowState?.isSidebarVisible ?? true)
                    ? L10n.tr("사이드바 숨기기") : L10n.tr("사이드바 보기")
            ) {
                windowState?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(windowState == nil)

            Button(showsAIPanel ? L10n.tr("AI 패널 숨기기") : L10n.tr("AI 패널 보기")) {
                showsAIPanel.toggle()
            }
            .keyboardShortcut("a", modifiers: [.control, .command])

            Button(
                (windowState?.isFocusMode ?? false)
                    ? L10n.tr("focusMode.exit") : L10n.tr("focusMode.enter")
            ) {
                windowState?.toggleFocusMode(showsAIPanel: $showsAIPanel)
            }
            .keyboardShortcut("d", modifiers: [.control, .command])
            .disabled(windowState == nil)

            Divider()

            Button(L10n.tr("전체 회의에 질문하기…")) {
                windowState?.isShowingCrossMeetingAsk = true
            }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(windowState == nil)

            Button(L10n.tr("전체 액션 아이템…")) {
                windowState?.isShowingActionItems = true
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(windowState == nil)

            Button(L10n.tr("weekly.menu")) {
                windowState?.isShowingWeeklyDashboard = true
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(windowState == nil)

            Divider()

            // Reader zoom for the transcript, browser-style — integrated inside macOS's native
            // View menu rather than spawning a second duplicate "보기/View" top-level menu.
            Button(L10n.tr("텍스트 크게")) {
                model.transcriptTextSize += 1
            }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(
                model.transcriptTextSize >= RecorderViewModel.textSizeNames.count - 1)

            Button(L10n.tr("텍스트 작게")) {
                model.transcriptTextSize -= 1
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(model.transcriptTextSize <= 0)

            Button(L10n.tr("실제 크기")) {
                model.transcriptTextSize = RecorderViewModel.defaultTextSize
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(model.transcriptTextSize == RecorderViewModel.defaultTextSize)

            Divider()
        }
    }
}
