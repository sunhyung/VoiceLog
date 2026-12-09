import Observation
import SwiftUI
import VoiceLogCore

/// Window chrome that both the views and the menu bar have to reach.
///
/// Owned per-window by `ContentView` and exposed through `focusedSceneValue`, so each window
/// keeps its own sidebar state and sheets. Commands live in the `Scene`, above every view, so
/// they read the focused window's instance via `@FocusedValue` instead of holding one shared
/// by every window.
///
/// Deliberately separate from ``RecorderViewModel``. That one owns recording, processing and
/// the library; window chrome is a different job, and folding it in would blur what the model
/// is for.
@MainActor
@Observable
final class WindowState {
    /// Whether the sidebar is showing.
    ///
    /// Assigned rather than toggled through `NavigationSplitView`'s own control: the built-in
    /// button re-vends the toolbar inside AppKit's layout pass and took the app down. See
    /// `ContentView.sidebarToggle`.
    var columnVisibility: NavigationSplitViewVisibility = .all

    /// Whether the "link import" sheet is up.
    ///
    /// Presented by `ContentView` rather than the sidebar, so the File menu can open it even
    /// while the sidebar — and with it the button that used to own the sheet — is hidden.
    var isShowingURLPrompt = false

    /// Draft URL typed into the link-import sheet. Lives here rather than in the sidebar so
    /// the menu and the sidebar open the same sheet with the same content.
    var urlDraft = ""

    /// Whether the reprocess confirmation is up. Set by both the transcript toolbar and the
    /// Record menu; presented once by `ContentView` so neither path can skip the confirm.
    var isConfirmingReprocess = false

    /// Recording awaiting single-item delete confirmation (shared by sidebar context menu & ⌘⌫).
    var pendingDeleteRecording: Recording?

    /// Whether the cross-meeting AI Q&A sheet (`⇧⌘K`) is presented.
    var isShowingCrossMeetingAsk = false

    /// Whether the Apple Voice Memos importer sheet (`⇧⌘I`) is presented.
    var isShowingVoiceMemos = false

    /// Whether the unified Action Items dashboard (`⇧⌘T`) is presented.
    var isShowingActionItems = false

    /// Whether the Weekly Analytics & Report dashboard (`⇧⌘W`) is presented.
    var isShowingWeeklyDashboard = false

    /// Distraction-free reading mode that collapses both sidebar and AI panel simultaneously.
    var isFocusMode = false
    private var preFocusSidebarVisibility: NavigationSplitViewVisibility = .all
    private var preFocusAIPanelVisible: Bool = true

    /// Transient bottom-center floating toast shared across sidebar, transcript, and export flows.
    struct ToastNotice: Equatable {
        let id = UUID()
        let message: String
        let systemImage: String
        let tint: Color

        static func == (lhs: ToastNotice, rhs: ToastNotice) -> Bool {
            lhs.id == rhs.id
        }
    }

    var toast: ToastNotice?
    private var toastDismissTask: Task<Void, Never>?

    func showToast(
        _ message: String,
        systemImage: String = "checkmark.circle.fill",
        tint: Color = .green,
        duration: Duration = .seconds(2.8)
    ) {
        toastDismissTask?.cancel()
        let notice = ToastNotice(message: message, systemImage: systemImage, tint: tint)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            toast = notice
        }
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, self?.toast?.id == notice.id else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.toast = nil
            }
        }
    }

    var isSidebarVisible: Bool { columnVisibility != .detailOnly }

    func toggleSidebar() {
        columnVisibility = isSidebarVisible ? .detailOnly : .all
        if isSidebarVisible { isFocusMode = false }
    }

    func sidebarVisibilityChanged() {
        if isSidebarVisible { isFocusMode = false }
    }

    func aiPanelVisibilityChanged(isVisible: Bool) {
        if isVisible { isFocusMode = false }
    }

    func toggleFocusMode(showsAIPanel: Binding<Bool>) {
        if isFocusMode {
            columnVisibility = preFocusSidebarVisibility
            showsAIPanel.wrappedValue = preFocusAIPanelVisible
            isFocusMode = false
        } else {
            preFocusSidebarVisibility = columnVisibility
            preFocusAIPanelVisible = showsAIPanel.wrappedValue
            columnVisibility = .detailOnly
            showsAIPanel.wrappedValue = false
            isFocusMode = true
        }
    }

    /// Opens the link-import sheet with a fresh draft. Both the sidebar button and the File
    /// menu go through here so a stale URL from a previous open never survives.
    func showURLPrompt() {
        urlDraft = ""
        isShowingURLPrompt = true
    }
}

private struct WindowStateKey: FocusedValueKey {
    typealias Value = WindowState
}

extension FocusedValues {
    var windowState: WindowState? {
        get { self[WindowStateKey.self] }
        set { self[WindowStateKey.self] = newValue }
    }
}
