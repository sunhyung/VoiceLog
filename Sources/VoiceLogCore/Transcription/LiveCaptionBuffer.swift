import Foundation

/// Assembles live captions from a recognizer's running output.
///
/// A streaming recognizer emits two kinds of result and they behave differently: *volatile*
/// text is its current guess at the words still being spoken and is **replaced** wholesale by
/// the next guess, while *finalized* text is settled and **appends** to what came before.
/// Treating them the same is the bug this type exists to prevent — appending volatile results
/// stutters the caption ("안녕 안녕하 안녕하세요"), and replacing on a final result throws the
/// meeting away one sentence at a time.
///
/// Pure state, no recognizer: this is where the mistakes are, so it is the part that can be
/// tested without a microphone.
public struct LiveCaptionBuffer: Sendable, Equatable {

    /// Text the recognizer has settled on. Only grows.
    public private(set) var finalized: String = ""
    /// The recognizer's current guess at what is being said right now.
    public private(set) var volatileText: String = ""

    public init() {}

    /// What to show: settled text with the current guess trailing it.
    public var displayText: String {
        switch (finalized.isEmpty, volatileText.isEmpty) {
        case (true, true): return ""
        case (false, true): return finalized
        case (true, false): return volatileText
        case (false, false): return finalized + " " + volatileText
        }
    }

    /// True while nothing has been recognised at all — the caller shows a placeholder.
    public var isEmpty: Bool { finalized.isEmpty && volatileText.isEmpty }

    /// Takes one result from the recognizer.
    ///
    /// - Parameter isFinal: `true` when the recognizer has settled on this text. A final result
    ///   supersedes whatever volatile guess preceded it, so the guess is cleared rather than
    ///   left on screen to be read twice.
    public mutating func accept(_ text: String, isFinal: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard isFinal else {
            volatileText = trimmed
            return
        }

        // An empty final result still ends the volatile phrase: the recognizer has decided the
        // guess was noise, and leaving it up would show words nobody said.
        volatileText = ""
        guard !trimmed.isEmpty else { return }

        if finalized.isEmpty {
            finalized = trimmed
        } else {
            finalized += " " + trimmed
        }
    }

    /// Clears everything, for the start of a new recording.
    public mutating func reset() {
        finalized = ""
        volatileText = ""
    }

    /// The last `limit` characters of the caption, for a fixed-height overlay.
    ///
    /// Cut on a word boundary where one exists, so a caption does not open mid-word. Korean
    /// does not space words the way English does, so when the window contains no space the raw
    /// character cut is used rather than dropping the line entirely.
    public func tail(limit: Int) -> String {
        let text = displayText
        guard limit > 0, text.count > limit else { return text }

        let cut = text.index(text.endIndex, offsetBy: -limit)
        let window = text[cut...]
        if let space = window.firstIndex(of: " ") {
            return String(window[window.index(after: space)...])
        }
        return String(window)
    }
}
