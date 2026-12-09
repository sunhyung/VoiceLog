import Foundation

/// How dictated text gets into the app the user is typing in.
public enum TextInsertionMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Leave the text on the clipboard for the user to paste.
    case clipboard
    /// Put the text on the pasteboard and synthesise ⌘V.
    case paste
    /// Synthesise the characters as keystrokes.
    case keystrokes

    public var id: String { rawValue }

    /// Whether macOS makes this method conditional on Accessibility permission.
    ///
    /// Only the two that fabricate keyboard events do. That permission is not a narrow one —
    /// granting it lets an app watch and drive everything on the machine — so being able to
    /// dictate without it, at the cost of pressing ⌘V yourself, is worth keeping.
    public var requiresAccessibility: Bool {
        switch self {
        case .clipboard: return false
        case .paste, .keystrokes: return true
        }
    }

    public var displayName: String {
        switch self {
        case .clipboard: return L10n.tr("클립보드에 복사 (권한 불필요)")
        case .paste: return L10n.tr("커서 위치에 바로 입력")
        case .keystrokes: return L10n.tr("키 입력 시뮬레이션")
        }
    }

    public var summary: String {
        switch self {
        case .clipboard:
            return L10n.tr("dictation.method.clipboard.summary")
        case .paste:
            return L10n.tr("dictation.method.paste.summary")
        case .keystrokes:
            return L10n.tr("dictation.method.keystrokes.summary")
        }
    }
}

/// Which local ASR engine powers system-wide F5 dictation.
public enum DictationEngine: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Follow the main app's meeting transcription engine (Whisper / Apple / Parakeet).
    case followApp
    /// Cohere Transcribe 2.0 Nano (450M, ~505 MB): ultra-fast (~70 ms/window) ANE dictation.
    case cohere2Nano
    /// Cohere Transcribe 2.0 (2B, ~4 GB FP16): highest multilingual & code-switching accuracy.
    case cohere2

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .followApp: return L10n.tr("dictation.engine.followApp")
        case .cohere2Nano: return L10n.tr("dictation.engine.cohere2Nano")
        case .cohere2: return L10n.tr("dictation.engine.cohere2")
        }
    }

    public var summary: String {
        switch self {
        case .followApp: return L10n.tr("dictation.engine.followApp.summary")
        case .cohere2Nano: return L10n.tr("dictation.engine.cohere2Nano.summary")
        case .cohere2: return L10n.tr("dictation.engine.cohere2.summary")
        }
    }

    public var cohereVariant: CohereModelVariant? {
        switch self {
        case .followApp: return nil
        case .cohere2Nano: return .transcribe2Nano
        case .cohere2: return .transcribe2
        }
    }
}

/// What the user configures before dictation can run.
public struct DictationSettings: Codable, Sendable, Equatable {
    /// Virtual key code of the hotkey. Defaults to F5, the key macOS itself uses for dictation.
    public var keyCode: UInt16
    /// Raw value of the modifier flags the hotkey requires.
    public var modifiers: UInt
    public var insertionMethod: TextInsertionMethod
    /// Whether to put the user's clipboard back after pasting.
    public var restoresPasteboard: Bool
    /// BCP-47 identifier to dictate in, or empty to follow the app's transcription language.
    public var localeIdentifier: String
    /// Local ASR backend used for F5 dictation.
    public var engine: DictationEngine
    /// Clean (filler-free) vs verbatim style when using a Cohere Transcribe 2 engine.
    public var cohereStyle: CohereTranscriptStyle

    public init(
        keyCode: UInt16 = 96,  // F5
        modifiers: UInt = 0,
        insertionMethod: TextInsertionMethod = .clipboard,
        restoresPasteboard: Bool = true,
        localeIdentifier: String = "",
        engine: DictationEngine = .followApp,
        cohereStyle: CohereTranscriptStyle = .clean
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.insertionMethod = insertionMethod
        self.restoresPasteboard = restoresPasteboard
        self.localeIdentifier = localeIdentifier
        self.engine = engine
        self.cohereStyle = cohereStyle
    }

    /// Decodes leniently, so settings written by an older build still load rather than silently
    /// resetting the user's hotkey to the default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try container.decodeIfPresent(UInt16.self, forKey: .keyCode) ?? 96
        modifiers = try container.decodeIfPresent(UInt.self, forKey: .modifiers) ?? 0
        // Only the absent key falls back. Someone who already chose to have text typed for them
        // keeps that choice — the default is about what a new user is asked to grant, not about
        // overriding a decision already made.
        insertionMethod =
            try container.decodeIfPresent(TextInsertionMethod.self, forKey: .insertionMethod)
            ?? .clipboard
        restoresPasteboard =
            try container.decodeIfPresent(Bool.self, forKey: .restoresPasteboard) ?? true
        localeIdentifier =
            try container.decodeIfPresent(String.self, forKey: .localeIdentifier) ?? ""
        engine =
            try container.decodeIfPresent(DictationEngine.self, forKey: .engine) ?? .followApp
        cohereStyle =
            try container.decodeIfPresent(CohereTranscriptStyle.self, forKey: .cohereStyle)
            ?? .clean
    }
}

/// Where a dictation attempt is, from pressing the hotkey to text appearing.
public enum DictationState: String, Equatable, Sendable {
    case idle
    case recording
    case transcribing
    case inserting
}

/// What the caller should do with a hotkey press.
public enum DictationAction: Equatable, Sendable {
    case startRecording
    case stopAndTranscribe
    /// A press arrived while the previous attempt was still working.
    case busy
}

/// The dictation state machine.
///
/// A state machine rather than a pile of booleans because the failure that matters is
/// re-entrancy: the hotkey fires again while the previous attempt is still transcribing, and
/// two recordings race to write into the same field. Separated from the hotkey, the recorder
/// and the text insertion so the ordering rules can be tested without a microphone or an
/// accessibility prompt — which is exactly the part of this feature that cannot be tested here.
public struct DictationSession: Sendable, Equatable {

    public private(set) var state: DictationState = .idle

    public init() {}

    public var isRunning: Bool { state != .idle }

    /// Decides what a hotkey press means in the current state.
    public mutating func handleHotkey() -> DictationAction {
        switch state {
        case .idle:
            state = .recording
            return .startRecording
        case .recording:
            state = .transcribing
            return .stopAndTranscribe
        case .transcribing, .inserting:
            // Deliberately not queued. A second dictation whose text arrives later would insert
            // into whatever field the user had moved to by then.
            return .busy
        }
    }

    /// Transcription produced text and it is about to be inserted.
    public mutating func beginInserting() {
        guard state == .transcribing else { return }
        state = .inserting
    }

    /// The attempt finished, successfully or not.
    public mutating func finish() {
        state = .idle
    }

    /// Abandons whatever is in flight — used when the user cancels or a step fails.
    public mutating func cancel() {
        state = .idle
    }
}

/// Cleans up recognizer output before it is typed into someone's document.
public enum DictationText {

    /// Text ready to insert, or `nil` when there is nothing worth inserting.
    ///
    /// Blank results must return `nil` rather than an empty string: pasting nothing still
    /// replaces the user's selection, so a dictation that heard only silence would delete
    /// whatever they had highlighted.
    public static func prepared(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // Newlines from pauses would submit a single-line field; runs of spaces are recognizer
        // artefacts that read as typos in a document.
        text = text.replacingOccurrences(of: "\r\n", with: " ")
        text = text.replacingOccurrences(of: "\n", with: " ")
        text = text.replacingOccurrences(of: "\r", with: " ")
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
