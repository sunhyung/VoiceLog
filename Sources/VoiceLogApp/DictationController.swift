import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import OSLog
import VoiceLogCore

/// System-wide dictation: press a hotkey anywhere, speak, and the text lands in whatever app
/// has focus.
///
/// Two permissions are involved and they fail differently. The microphone prompt is the same
/// one recording already uses. Accessibility is the one that surprises people: without it the
/// hotkey never fires and the synthesised paste goes nowhere — so this checks for it up front
/// and says so, rather than letting someone dictate into a void.
///
/// The audio never reaches the library. A dictated sentence is not a meeting, and filing every
/// one as a recording would bury the meetings that matter.
@MainActor
@Observable
final class DictationController {

    private let log = Logger(subsystem: "app.voicelog", category: "Dictation")

    private(set) var session = DictationSession()
    var lastError: String?

    var settings: DictationSettings {
        didSet {
            guard settings != oldValue else { return }
            persist()
            if isEnabled { registerHotkey() }
        }
    }

    var isEnabled: Bool = false {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? registerHotkey() : unregisterHotkey()
        }
    }

    /// Whether macOS will let this app watch for the hotkey and send the paste.
    var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    private var monitor: Any?
    private var captureSession: CaptureSession?
    private var captureDirectory: URL?
    private let engineProvider: @MainActor () -> (TranscriptionEngine, String)

    private static let settingsKey = "VoiceLog.dictation"
    private static let enabledKey = "VoiceLog.dictationEnabled"

    /// - Parameter engineProvider: Supplies the engine and language to dictate with, so
    ///   dictation follows the app's settings rather than keeping a second copy that can drift.
    init(engineProvider: @escaping @MainActor () -> (TranscriptionEngine, String)) {
        self.engineProvider = engineProvider

        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
            let saved = try? JSONDecoder().decode(DictationSettings.self, from: data)
        {
            settings = saved
        } else {
            settings = DictationSettings()
        }
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if isEnabled { registerHotkey() }
    }

    /// Opens the Accessibility pane, since this cannot be granted from inside the app.
    func requestAccessibilityPermission() {
        // Prompting through the API shows the system alert with its "Open System Settings"
        // button, which is a shorter path than describing where to click.
        // The constant is a global `var` in the C header, which Swift 6 will not let a
        // concurrent context read. Its value is fixed and documented, so it is spelled out.
        _ = AXIsProcessTrustedWithOptions(
            ["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    // MARK: - Hotkey

    private func registerHotkey() {
        unregisterHotkey()
        let wanted = NSEvent.ModifierFlags(rawValue: settings.modifiers)
        let code = settings.keyCode

        // A global monitor sees keys while other apps are frontmost — which is the entire
        // point — and needs Accessibility. It cannot swallow the event, so a hotkey the focused
        // app also uses will reach both; that is why the default is F5.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == code,
                event.modifierFlags.intersection(.deviceIndependentFlagsMask) == wanted
            else { return }
            Task { @MainActor in self?.hotkeyPressed() }
        }
        log.info("Dictation hotkey registered (code \(code))")
    }

    private func unregisterHotkey() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func hotkeyPressed() {
        switch session.handleHotkey() {
        case .startRecording:
            Task { await startRecording() }
        case .stopAndTranscribe:
            Task { await stopAndInsert() }
        case .busy:
            // Saying so beats appearing dead: the previous dictation is still working.
            NSSound.beep()
        }
    }

    // MARK: - Recording

    private func startRecording() async {
        guard hasAccessibilityPermission else {
            session.cancel()
            lastError = """
                손쉬운 사용 권한이 필요합니다. 권한이 없으면 단축키가 동작하지 않고 \
                텍스트를 다른 앱에 넣을 수 없습니다.
                """
            requestAccessibilityPermission()
            return
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceLogDictation-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            // Microphone only: dictation is the user speaking, and capturing system audio would
            // put whatever else is playing into their document.
            let capture = CaptureSession(
                directory: directory, capturesMicrophone: true, capturesSystemAudio: false)
            try await capture.start()
            captureSession = capture
            captureDirectory = directory
        } catch {
            session.cancel()
            lastError = error.localizedDescription
            try? FileManager.default.removeItem(at: directory)
            log.error("Dictation recording failed to start: \(error.localizedDescription)")
        }
    }

    private func stopAndInsert() async {
        guard let capture = captureSession, let directory = captureDirectory else {
            session.cancel()
            return
        }
        captureSession = nil
        captureDirectory = nil
        // The audio was a means to some text; keeping it would accumulate recordings of every
        // sentence the user ever dictated.
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            let result = try await capture.stop()
            guard let track = result.microphoneTrackURL else {
                session.cancel()
                return
            }

            let (engine, appLocale) = engineProvider()
            let identifier =
                settings.localeIdentifier.isEmpty ? appLocale : settings.localeIdentifier
            let words = try await engine.makeTranscriber().transcribe(
                fileURL: track, locale: Locale(identifier: identifier))

            guard let text = DictationText.prepared(words.map(\.text).joined()) else {
                // Nothing was said. Inserting an empty string would still replace whatever the
                // user had selected, so this stops here.
                session.finish()
                return
            }

            session.beginInserting()
            insert(text)
            session.finish()
        } catch {
            session.cancel()
            lastError = error.localizedDescription
            log.error("Dictation failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Insertion

    private func insert(_ text: String) {
        switch settings.insertionMethod {
        case .paste: paste(text)
        case .keystrokes: typeOut(text)
        }
    }

    /// Puts the text on the pasteboard, sends ⌘V, and puts the clipboard back.
    ///
    /// Pasting is the reliable route for Korean: synthesising Hangul as keystrokes goes through
    /// the input method's composition buffer and comes out mangled. The cost is borrowing the
    /// user's clipboard, so it is restored — losing what someone had copied is a small theft,
    /// but it is entirely ours.
    private func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved = settings.restoresPasteboard ? pasteboard.string(forType: .string) : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }

        guard let saved else { return }
        // The paste is asynchronous — the target app has not read the pasteboard yet when this
        // returns, so restoring immediately would put the old text back before it is used.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            pasteboard.clearContents()
            pasteboard.setString(saved, forType: .string)
        }
    }

    /// Sends the text as individual keystrokes, leaving the clipboard alone.
    private func typeOut(_ text: String) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for character in text {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { continue }
            var units = Array(String(character).utf16)
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }
}
