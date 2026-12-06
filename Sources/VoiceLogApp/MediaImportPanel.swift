import AppKit
import VoiceLogCore

/// Asks the user for audio or video files to import.
///
/// Shared because there are two ways in — the sidebar button and the File menu — and a picker
/// that accepts different file types depending on which one you used would be a bug nobody
/// would think to look for.
@MainActor
enum MediaImportPanel {

    /// - Returns: What the user chose, or empty if they cancelled.
    static func chooseFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = MediaImporter.supportedContentTypes
        panel.prompt = L10n.tr("가져오기")
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }
}
