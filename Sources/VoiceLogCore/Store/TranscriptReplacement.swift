import Foundation

/// Find-and-replace across a whole transcript.
///
/// Segments can already be edited one at a time, which is fine for a slip and useless against a
/// recogniser's habit: a name it hears wrong once has usually heard it wrong in every segment,
/// and fixing eight of them by hand is eight chances to fix seven. The vocabulary handles terms
/// known in advance; this handles the ones discovered while reading.
public enum TranscriptReplacement {

    /// One occurrence, located well enough to be counted and highlighted.
    public struct Match: Hashable, Sendable {
        public let segmentID: UUID
        /// Where the occurrence sits within that segment's text.
        public let range: Range<String.Index>

        public init(segmentID: UUID, range: Range<String.Index>) {
            self.segmentID = segmentID
            self.range = range
        }
    }

    /// Every occurrence of `search`, in transcript order.
    ///
    /// Counted separately from replacing so the user can be told how much a change will touch
    /// before it touches it. A blanket rewrite of a transcript is not something to discover
    /// afterwards.
    public static func matches(
        of search: String,
        in segments: [TranscriptSegment],
        caseSensitive: Bool = false
    ) -> [Match] {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]

        var found: [Match] = []
        for segment in segments {
            var searchStart = segment.text.startIndex
            while searchStart < segment.text.endIndex,
                let range = segment.text.range(
                    of: search, options: options, range: searchStart..<segment.text.endIndex)
            {
                found.append(Match(segmentID: segment.id, range: range))
                // Resume past this hit, never inside it: a term that overlaps itself would
                // otherwise be found again within the match just taken.
                searchStart = range.upperBound
            }
        }
        return found
    }

    /// The transcript with every occurrence of `search` replaced by `replacement`.
    ///
    /// Only the text changes. Identity, timing, speaker and track are carried through untouched —
    /// the transcript's structure is not what the user asked to edit, and a replacement that
    /// shifted a segment's range would quietly break speaker attribution and playback both.
    public static func replacing(
        _ search: String,
        with replacement: String,
        in segments: [TranscriptSegment],
        caseSensitive: Bool = false
    ) -> [TranscriptSegment] {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return segments
        }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]

        return segments.map { segment in
            var updated = segment
            updated.text = replace(in: segment.text, search, with: replacement, options: options)
            return updated
        }
    }

    /// One left-to-right pass, writing into a fresh string.
    ///
    /// `replacingOccurrences` would do this too, but building the result explicitly is what
    /// guarantees the scan never re-enters text it has already written — a replacement that
    /// contains the search term ("회의" → "정기 회의") would otherwise feed on itself.
    private static func replace(
        in text: String,
        _ search: String,
        with replacement: String,
        options: String.CompareOptions
    ) -> String {
        var result = ""
        var position = text.startIndex

        while position < text.endIndex,
            let range = text.range(of: search, options: options, range: position..<text.endIndex)
        {
            result += text[position..<range.lowerBound]
            result += replacement
            position = range.upperBound
        }
        result += text[position...]
        return result
    }
}
