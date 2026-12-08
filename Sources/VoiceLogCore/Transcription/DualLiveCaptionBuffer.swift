import Foundation

/// Combines live captions arriving concurrently from the local microphone and system-audio
/// tracks into a single chronological, speaker-labelled stream for both the live caption overlay
/// and the mid-meeting AI Copilot.
public struct DualLiveCaptionBuffer: Equatable, Sendable {

    public struct Entry: Equatable, Sendable {
        public let track: AudioTrack
        public let text: String
    }

    private var entries: [Entry] = []
    private var lastMicFinalizedLength: Int = 0
    private var lastSystemFinalizedLength: Int = 0
    private var micVolatile: String = ""
    private var systemVolatile: String = ""

    public init() {}

    /// Consumes the latest `LiveCaptionBuffer` snapshot emitted for `track`.
    public mutating func update(from buffer: LiveCaptionBuffer, track: AudioTrack) {
        let finalized = buffer.finalized
        let prevLen = track == .microphone ? lastMicFinalizedLength : lastSystemFinalizedLength

        // Detect recognizer restart (e.g. after pause/resume) where `finalized` resets shorter.
        let effectivePrevLen = finalized.count < prevLen ? 0 : prevLen
        if finalized.count > effectivePrevLen {
            let startIdx = finalized.index(finalized.startIndex, offsetBy: effectivePrevLen)
            let delta = String(finalized[startIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !delta.isEmpty {
                if let last = entries.last, last.track == track {
                    entries[entries.count - 1] = Entry(track: track, text: last.text + " " + delta)
                } else {
                    entries.append(Entry(track: track, text: delta))
                }
            }
        }

        if track == .microphone {
            lastMicFinalizedLength = finalized.count
            micVolatile = buffer.volatileText
        } else {
            lastSystemFinalizedLength = finalized.count
            systemVolatile = buffer.volatileText
        }
    }

    public mutating func reset() {
        entries.removeAll()
        lastMicFinalizedLength = 0
        lastSystemFinalizedLength = 0
        micVolatile = ""
        systemVolatile = ""
    }

    /// Resets per-session recognizer lengths (after pause/resume) while preserving accumulated
    /// entries from earlier in the same recording.
    public mutating func prepareForResume() {
        lastMicFinalizedLength = 0
        lastSystemFinalizedLength = 0
        micVolatile = ""
        systemVolatile = ""
    }

    public var isEmpty: Bool {
        entries.isEmpty && micVolatile.isEmpty && systemVolatile.isEmpty
    }

    /// Full chronological conversation transcript suitable for the Live AI Copilot.
    public func fullTranscript(
        meLabel: String = L10n.tr("나"),
        remoteLabel: String = L10n.tr("상대")
    ) -> String {
        var lines: [String] = []
        let hasBothTracks =
            entries.contains { $0.track == .system } || !systemVolatile.isEmpty

        for entry in entries {
            if hasBothTracks {
                let speaker = entry.track == .microphone ? meLabel : remoteLabel
                lines.append("[\(speaker)] \(entry.text)")
            } else {
                lines.append(entry.text)
            }
        }
        if !systemVolatile.isEmpty {
            lines.append(hasBothTracks ? "[\(remoteLabel)] \(systemVolatile)" : systemVolatile)
        }
        if !micVolatile.isEmpty {
            lines.append(hasBothTracks ? "[\(meLabel)] \(micVolatile)" : micVolatile)
        }
        return lines.joined(separator: "\n")
    }

    /// Compact tail excerpt for the sidebar live-caption overlay.
    public func tail(
        limit: Int,
        meLabel: String = L10n.tr("나"),
        remoteLabel: String = L10n.tr("상대")
    ) -> String {
        let text = fullTranscript(meLabel: meLabel, remoteLabel: remoteLabel)
        guard limit > 0, text.count > limit else { return text }
        let cut = text.index(text.endIndex, offsetBy: -limit)
        let window = text[cut...]
        if let newline = window.firstIndex(of: "\n") {
            let after = window[window.index(after: newline)...]
            if !after.isEmpty { return String(after) }
        }
        if let space = window.firstIndex(of: " ") {
            return String(window[window.index(after: space)...])
        }
        return String(window)
    }
}
