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

    /// Whether macOS will let this app fabricate the keystrokes that place the text.
    ///
    /// The hotkey itself does not depend on this — it is registered with the system rather than
    /// watched for — so dictation still runs without it as long as the text is only copied.
    var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    /// True when the chosen insertion method cannot work with the permissions currently held.
    var needsAccessibility: Bool {
        settings.insertionMethod.requiresAccessibility && !hasAccessibilityPermission
    }

    /// Set after a clipboard-mode dictation, so the user is told where the text went. Nothing
    /// visibly happens in that mode, and silence would read as the dictation having failed.
    var clipboardNotice: String?

    /// True while downloading/compiling a dedicated dictation model (e.g. Cohere Transcribe 2 Nano).
    private(set) var isPreparingModel = false

    /// Incremented after a model download succeeds so Settings refreshes its cached-status badge.
    private(set) var modelCacheRevision = 0

    var isSelectedModelDownloaded: Bool {
        _ = modelCacheRevision
        guard let variant = settings.engine.cohereVariant else { return true }
        return CohereTranscriber.isModelDownloaded(for: variant)
    }

    func prepareSelectedModel() async {
        guard let variant = settings.engine.cohereVariant, !isPreparingModel else { return }
        isPreparingModel = true
        lastError = nil
        defer { isPreparingModel = false }
        do {
            try await CohereTranscriber(variant: variant).prepare()
            modelCacheRevision += 1
        } catch {
            lastError = error.localizedDescription
            log.error("Cohere dictation model prepare failed: \(error.localizedDescription)")
        }
    }

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var captureSession: CaptureSession?
    private var captureDirectory: URL?
    private let engineProvider: @MainActor () -> (TranscriptionEngine, String, Vocabulary)

    private static let settingsKey = "VoiceLog.dictation"
    private static let enabledKey = "VoiceLog.dictationEnabled"

    /// - Parameter engineProvider: Supplies the engine, language and vocabulary to dictate with,
    ///   so dictation follows the app's settings rather than keeping a second copy that can
    ///   drift. The vocabulary matters most here: dictation is where names get typed.
    init(engineProvider: @escaping @MainActor () -> (TranscriptionEngine, String, Vocabulary)) {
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

    /// Claims the hotkey through the Carbon Event Manager.
    ///
    /// The obvious alternative, `NSEvent.addGlobalMonitorForEvents`, is a keylogger as far as
    /// macOS is concerned: it sees every key in every app, and so requires Accessibility — far
    /// more than dictation needs. A registered hotkey is the opposite. The system tells this app
    /// about one combination and nothing else, it needs no permission at all, and it consumes
    /// the press, so the focused app no longer receives the key as well.
    private func registerHotkey() {
        unregisterHotkey()

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID)
                guard status == noErr, hotKeyID.signature == DictationController.hotkeySignature else {
                    return OSStatus(eventNotHandledErr)
                }
                // Carbon dispatches hotkeys on the main thread, which is where this object lives.
                MainActor.assumeIsolated {
                    Unmanaged<DictationController>.fromOpaque(context)
                        .takeUnretainedValue()
                        .hotkeyPressed()
                }
                return noErr
            }, 1, &spec, context, &handlerRef)

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(settings.keyCode),
            Self.carbonModifiers(from: settings.modifiers),
            EventHotKeyID(signature: Self.hotkeySignature, id: 1),
            GetEventDispatcherTarget(),
            0,
            &ref)

        guard status == noErr, ref != nil else {
            // Almost always because another app already holds the combination. Saying so is the
            // only way the user can act on it; a hotkey that silently does nothing is worse.
            lastError = L10n.tr("단축키를 등록하지 못했습니다. 다른 앱이 이미 같은 조합을 쓰고 있을 수 있습니다.")
            log.error("RegisterEventHotKey failed with status \(status)")
            return
        }
        hotKeyRef = ref
        log.info("Dictation hotkey registered (code \(self.settings.keyCode))")
    }

    private func unregisterHotkey() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }

    /// `NSEvent.ModifierFlags` in the encoding Carbon expects.
    private static func carbonModifiers(from raw: UInt) -> UInt32 {
        let flags = NSEvent.ModifierFlags(rawValue: raw)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }

    /// Four-character code identifying this app's hotkeys: 'VLDG'.
    private static let hotkeySignature: OSType = 0x564C_4447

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
        // Checked before recording rather than after, so a missing permission is reported while
        // the user is still at the keyboard expecting something to happen — not after they have
        // spoken a paragraph that then has nowhere to go.
        guard !needsAccessibility else {
            session.cancel()
            lastError = L10n.tr(
                "dictation.error.needsAccessibility",
                settings.insertionMethod.displayName,
                TextInsertionMethod.clipboard.displayName)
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

            // Skip invoking the recognizer when the microphone heard only silence, matching
            // MeetingProcessor so Whisper cannot hallucinate boilerplate over an empty room.
            guard AudioProbe.containsAudibleSound(track) else {
                session.finish()
                return
            }

            let conditionedURL = directory.appendingPathComponent("conditioned.wav")
            let audioURL = (try? AudioPreprocessor.processFile(at: track, outputURL: conditionedURL)) ?? track

            let (engine, appLocale, vocabulary) = engineProvider()
            let identifier =
                settings.localeIdentifier.isEmpty ? appLocale : settings.localeIdentifier
            let targetLocale = Locale(identifier: identifier)

            let rawText: String
            if let variant = settings.engine.cohereVariant {
                let output = try await CohereTranscriber(variant: variant).transcribeText(
                    fileURL: audioURL,
                    locale: targetLocale,
                    style: settings.cohereStyle)
                modelCacheRevision += 1
                rawText = VocabularyCorrection.apply(to: output.text, vocabulary: vocabulary)
            } else {
                let prompt = VocabularyPrompt.text(for: vocabulary.phrases)
                let words = VocabularyCorrection.apply(
                    try await engine.makeTranscriber().transcribe(
                        fileURL: audioURL, locale: targetLocale, prompt: prompt),
                    vocabulary: vocabulary)
                rawText = words.map(\.text).joined()
            }

            guard let text = DictationText.prepared(rawText) else {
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
        case .clipboard: copyToClipboard(text)
        case .paste: paste(text)
        case .keystrokes: typeOut(text)
        }
    }

    /// Leaves the text on the clipboard and says so.
    ///
    /// The whole point of this mode is that the app never fabricates a keystroke, so the last
    /// step is the user's: ⌘V, wherever they actually want it. Nothing here needs Accessibility.
    /// The previous clipboard contents are not restored — they have been replaced on purpose,
    /// and putting them back would take away the thing the user is about to paste.
    private func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        clipboardNotice = L10n.tr("클립보드에 복사했습니다 — ⌘V로 붙여넣으세요.")
        // A sound because the user is usually looking at another app, where this window's
        // status text is not visible.
        NSSound(named: "Tink")?.play()

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            self?.clipboardNotice = nil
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
