import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import OSLog
import VoiceLogCore

/// Opt-in system-wide recording hotkeys via Carbon `RegisterEventHotKey`.
///
/// Unlike `NSEvent.addGlobalMonitorForEvents`, Carbon hotkeys require zero Accessibility
/// permission and work reliably while Zoom, Google Meet, Chrome, or Slack is focused.
///
/// Shortcuts:
/// - `⌃⌥R`: Start or stop recording
/// - `⌃⌥P`: Pause or resume recording
/// - `⌃⌥M`: Drop a timestamp bookmark while recording
@MainActor
@Observable
final class GlobalHotkeysController {

    var isEnabled: Bool = false {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            isEnabled ? registerHotkeys() : unregisterHotkeys()
        }
    }

    var lastError: String?

    var onToggleRecording: (@MainActor () async -> Void)?
    var onTogglePause: (@MainActor () async -> Void)?
    var onAddBookmark: (@MainActor () -> Void)?

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    private let log = Logger(subsystem: "app.voicelog", category: "GlobalHotkeys")

    private static let enabledKey = "VoiceLog.globalRecordingHotkeysEnabled"
    /// Four-character signature `'VLRC'` distinct from DictationController's `'VLDG'`.
    private static let hotkeySignature: OSType = 0x564C_5243

    private enum HotkeyID: UInt32, CaseIterable {
        case toggleRecording = 1
        case togglePause = 2
        case addBookmark = 3

        var keyCode: UInt32 {
            switch self {
            case .toggleRecording: return UInt32(kVK_ANSI_R)
            case .togglePause: return UInt32(kVK_ANSI_P)
            case .addBookmark: return UInt32(kVK_ANSI_M)
            }
        }

        var modifiers: UInt32 {
            UInt32(controlKey | optionKey)
        }
    }

    init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if isEnabled {
            registerHotkeys()
        }
    }

    private func registerHotkeys() {
        unregisterHotkeys()
        lastError = nil

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed))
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
                guard status == noErr, hotKeyID.signature == GlobalHotkeysController.hotkeySignature
                else {
                    return OSStatus(eventNotHandledErr)
                }
                let rawID = hotKeyID.id
                MainActor.assumeIsolated {
                    Unmanaged<GlobalHotkeysController>.fromOpaque(context)
                        .takeUnretainedValue()
                        .handleHotkey(id: rawID)
                }
                return noErr
            }, 1, &spec, context, &handlerRef)

        var failed = false
        for item in HotkeyID.allCases {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                item.keyCode,
                item.modifiers,
                EventHotKeyID(signature: Self.hotkeySignature, id: item.rawValue),
                GetEventDispatcherTarget(),
                0,
                &ref)
            if status == noErr, let ref {
                hotKeyRefs.append(ref)
            } else {
                failed = true
                log.error(
                    "RegisterEventHotKey failed for id \(item.rawValue) with status \(status)")
            }
        }

        if failed {
            lastError = L10n.tr("hotkeys.error.conflict")
        }
    }

    private func unregisterHotkeys() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
        handlerRef = nil
    }

    private func handleHotkey(id: UInt32) {
        guard let hotkey = HotkeyID(rawValue: id) else { return }
        switch hotkey {
        case .toggleRecording:
            Task { await onToggleRecording?() }
        case .togglePause:
            Task { await onTogglePause?() }
        case .addBookmark:
            onAddBookmark?()
            NSSound(named: "Tink")?.play()
        }
    }
}
