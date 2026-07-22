import Foundation

/// Joins what was said (word timings from the recognizer) to who said it
/// (speaker spans from the diarizer).
///
/// The two pipelines run independently and produce boundaries that never line up exactly,
/// so words are attributed by *majority overlap* rather than by containment. A word that
/// lands in a diarization gap — a breath, a laugh, a moment the segmenter marked as
/// silence — snaps to the nearest span instead of being dropped or mislabelled.
public enum TranscriptMerger {

    /// Default pause, in seconds, that ends a segment even when the speaker has not changed.
    /// Roughly a sentence boundary in conversational speech.
    public static let defaultMaxGap: TimeInterval = 1.5

    /// Attributes each word to a speaker, then coalesces consecutive words into segments.
    ///
    /// - Parameters:
    ///   - words: Recognized words with timings. Order does not matter; they are sorted.
    ///   - spans: Diarizer output. When empty, everything is attributed to `fallbackSpeakerID`.
    ///   - track: Which capture track these words came from; copied onto every segment.
    ///   - fallbackSpeakerID: Speaker used when `spans` is empty.
    ///   - maxGap: Silence between two words that forces a segment break.
    /// - Returns: Segments in chronological order. Never contains empty text.
    public static func merge(
        words: [TimedWord],
        with spans: [DiarizedSpan],
        track: AudioTrack,
        fallbackSpeakerID: String,
        maxGap: TimeInterval = defaultMaxGap
    ) -> [TranscriptSegment] {
        let ordered =
            words
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.range < $1.range }

        guard !ordered.isEmpty else { return [] }

        var segments: [TranscriptSegment] = []
        var currentWords: [TimedWord] = []
        var currentSpeaker = ""

        func flush() {
            guard let first = currentWords.first, let last = currentWords.last else { return }
            let text = currentWords.map(\.text).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            currentWords.removeAll()
            guard !text.isEmpty else { return }
            segments.append(
                TranscriptSegment(
                    track: track,
                    speakerID: currentSpeaker,
                    range: TimeRange(start: first.range.start, end: last.range.end),
                    text: text,
                    isFinal: true))
        }

        for word in ordered {
            let speaker = speakerID(for: word, in: spans) ?? fallbackSpeakerID
            let gapTooLong =
                (currentWords.last?.range.end).map { word.range.start - $0 > maxGap } ?? false

            if !currentWords.isEmpty && (speaker != currentSpeaker || gapTooLong) {
                flush()
            }
            currentSpeaker = speaker
            currentWords.append(word)
        }
        flush()

        return segments
    }

    /// The span `word` overlaps most. Falls back to the nearest span when it overlaps none,
    /// and returns `nil` only when there are no spans at all.
    private static func speakerID(for word: TimedWord, in spans: [DiarizedSpan]) -> String? {
        guard !spans.isEmpty else { return nil }

        var best: (id: String, overlap: TimeInterval)?
        for span in spans {
            let overlap = word.range.overlap(with: span.range)
            guard overlap > 0 else { continue }
            if overlap > (best?.overlap ?? 0) {
                best = (span.speakerID, overlap)
            }
        }
        if let best { return best.id }

        // No overlap: attach to whichever span sits closest in time.
        var nearest: (id: String, distance: TimeInterval)?
        for span in spans {
            let distance = max(span.range.start - word.range.end, word.range.start - span.range.end)
            if distance < (nearest?.distance ?? .infinity) {
                nearest = (span.speakerID, distance)
            }
        }
        return nearest?.id
    }
}
