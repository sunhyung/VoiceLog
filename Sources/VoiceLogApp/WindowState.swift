import Observation
import SwiftUI

/// Window chrome that both the views and the menu bar have to reach.
///
/// These two started as `@State` inside `ContentView` and `RecorderPanel`, which is the right
/// default — until a menu command needs them. Commands live in the `Scene`, above every view,
/// so view-local state is invisible to them, and a menu bar that cannot show or hide the
/// sidebar is not much of a menu bar.
///
/// Deliberately separate from ``RecorderViewModel``. That one owns recording, processing and
/// the library; window chrome is a different job, and folding it in would blur what the model
/// is for. There is one window, so one instance of this is enough.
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
    var isShowingURLPrompt = false

    var isSidebarVisible: Bool { columnVisibility != .detailOnly }

    func toggleSidebar() {
        columnVisibility = isSidebarVisible ? .detailOnly : .all
    }
}
