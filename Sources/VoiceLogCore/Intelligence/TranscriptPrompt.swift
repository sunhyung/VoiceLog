import Foundation

/// Turns a recording into the plain text a language model sees, and splits it when the meeting
/// is longer than the model can read in one go.
///
/// Deliberately separate from `TranscriptExporter`: that produces files for people, this
/// produces input for a model. They want different things — a model needs speaker attribution
/// on every line and no markdown decoration, and it needs to be splittable.
public enum TranscriptPrompt {

    /// Roughly how many characters to put in one request.
    ///
    /// A character count is a crude stand-in for a token count, but it is the only measure
    /// available without shipping a tokenizer per provider, and erring small only costs an
    /// extra round trip. 12k characters is comfortable even for an 8k-context local model.
    public static let defaultChunkLimit = 12_000

    /// One line per segment: `[mm:ss] 화자: 내용`.
    ///
    /// Timecodes are included because they let the model answer "when did we discuss X", and
    /// they give the user something to check an answer against.
    public static func render(_ recording: Recording) -> String {
        recording.segments.map { line(for: $0, in: recording) }.joined(separator: "\n")
    }

    private static func line(for segment: TranscriptSegment, in recording: Recording) -> String {
        let name = recording.displayName(forSpeakerID: segment.speakerID)
        return "[\(timecode(segment.range.start))] \(name): \(segment.text)"
    }

    /// The transcript split into pieces no larger than `limit` characters.
    ///
    /// Splits only on segment boundaries. Cutting a sentence in half would hand the model two
    /// fragments it cannot interpret, which is worse than a chunk slightly over budget — so a
    /// single segment longer than `limit` is emitted alone rather than divided.
    ///
    /// Returns an empty array for a transcript with no segments, so callers can distinguish
    /// "nothing to summarise" from "one empty chunk".
    public static func chunks(
        _ recording: Recording, limit: Int = defaultChunkLimit
    ) -> [String] {
        guard !recording.segments.isEmpty else { return [] }
        let limit = max(1, limit)

        var chunks: [String] = []
        var current: [String] = []
        var currentLength = 0

        for segment in recording.segments {
            let text = line(for: segment, in: recording)
            // +1 for the newline that will join it to the previous line.
            let addition = current.isEmpty ? text.count : text.count + 1

            if !current.isEmpty, currentLength + addition > limit {
                chunks.append(current.joined(separator: "\n"))
                current = []
                currentLength = 0
            }
            currentLength += current.isEmpty ? text.count : text.count + 1
            current.append(text)
        }

        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }

    /// A short header giving the model the context a bare transcript lacks.
    public static func header(for recording: Recording) -> String {
        var parts = [L10n.tr("제목: %@", recording.title)]
        parts.append(L10n.tr("날짜: %@", Self.dateFormatter.string(from: recording.createdAt)))
        parts.append(L10n.tr("길이: %@", timecode(recording.duration)))
        if !recording.speakers.isEmpty {
            parts.append(
                L10n.tr("화자: %@", recording.speakers.map(\.displayName).joined(separator: ", ")))
        }
        return parts.joined(separator: " · ")
    }

    /// Formats user-dropped timestamp bookmarks so AI prompts prioritize highlighted moments.
    public static func bookmarksSection(for recording: Recording) -> String? {
        let list = recording.bookmarkList
        guard !list.isEmpty else { return nil }
        let items = list.map { bm -> String in
            let tc = "[\(timecode(bm.time))]"
            if let note = bm.note, !note.isEmpty {
                return "- \(tc) \(note)"
            }
            return "- \(tc)"
        }
        return L10n.tr("prompt.bookmarks.header") + "\n" + items.joined(separator: "\n")
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    static func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}
