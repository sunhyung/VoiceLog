import Foundation

/// Counts the symptoms of words handed to the wrong speaker.
///
/// There is no reference transcript for a real meeting and producing one by ear costs hours, so
/// attribution accuracy cannot be measured directly. What can be measured is the shape of the
/// mistake: a speaker change landing in the middle of a sentence, a one-second speaker appearing
/// inside someone else's turn. Those are countable, and they are what a reader actually trips
/// over.
///
/// Measured on a real 63.7-minute seven-speaker meeting the count sits near 30 and does not
/// move: not for 5, 7 or 9 speakers, not for `minSegmentDuration` from 0.5 to 3.0, and not for
/// the upstream clustering rewrite. ``DiarizationEngine`` carries that table. So this exists to
/// detect a change rather than to chase one — if a library upgrade or a new engine ever does
/// move the number, this is what will show it.
public enum TranscriptAttribution {

    /// Consecutive segments from one speaker, joined.
    ///
    /// Segments are cut wherever the recogniser hears a pause, so one speaker's minute-long
    /// answer arrives as a dozen of them. A speaker change only means anything between turns.
    public struct Turn: Sendable, Hashable {
        public var speakerID: String
        public var range: TimeRange
        public var text: String
        /// The segment this turn opens with, so a caller can scroll to it.
        public var firstSegmentID: UUID
    }

    /// A speaker change that looks like it cut a sentence in half.
    public struct Suspect: Sendable, Hashable {
        /// Where the previous turn ended.
        public var at: TimeInterval
        public var from: String
        public var to: String
        /// The tail of the previous turn and the head of the next, for reading in context.
        public var before: String
        public var after: String
        /// The first segment of the turn that begins after the cut.
        ///
        /// Carried because a timestamp is not enough to act on. The transcript scrolls by
        /// segment identity, and the line worth looking at is the one that opens with the
        /// stolen words — not the one that trails off before them.
        public var segmentID: UUID
    }

    public struct Report: Sendable {
        public var turns: Int
        public var transitions: Int
        public var suspects: [Suspect]
        /// Diarization spans of two seconds or less, which is where speaker churn shows up.
        public var shortSpans: Int
        public var spans: Int
        public var medianTurnDuration: TimeInterval

        /// Share of speaker changes that cut a sentence, 0…1.
        public var suspectRate: Double {
            transitions > 0 ? Double(suspects.count) / Double(transitions) : 0
        }
    }

    // MARK: - Turns

    public static func turns(in segments: [TranscriptSegment]) -> [Turn] {
        var result: [Turn] = []
        for segment in segments.sorted(by: { $0.range.start < $1.range.start }) {
            if var last = result.last, last.speakerID == segment.speakerID {
                last.range = TimeRange(start: last.range.start, end: segment.range.end)
                last.text += " " + segment.text
                result[result.count - 1] = last
            } else {
                result.append(
                    Turn(
                        speakerID: segment.speakerID, range: segment.range, text: segment.text,
                        firstSegmentID: segment.id))
            }
        }
        return result
    }

    // MARK: - The heuristic

    /// Words that cannot end an utterance, because Korean grammar requires something after them.
    ///
    /// Determiners and conjunctions. "어떤" has to be followed by the noun it modifies, so a
    /// speaker change straight after it did not happen where the speaker stopped talking.
    static let danglingWords: Set<String> = [
        "어떤", "무슨", "이", "그", "저", "저런", "이런", "그런", "새", "한", "두", "세",
        "그리고", "근데", "그래서", "그러면", "또", "즉", "만약", "왜냐하면", "하지만",
    ]

    /// Endings that attach a word to whatever follows: particles, and the adnominal forms that
    /// turn a verb into a modifier.
    static let danglingSuffixes = [
        "하는", "되는", "있는", "없는", "같은", "처럼", "보다", "에서", "으로", "로", "의",
        "와", "과", "를", "을", "이", "가",
    ]

    /// Whether `text` breaks off needing another word.
    ///
    /// Deliberately narrow. The obvious test — "does it end in sentence-final punctuation" —
    /// called 52% of the transitions in a real meeting suspect, and reading a sample showed
    /// about half were ordinary interruption and trailing off, which is how people talk. This
    /// asks the stricter question of whether Korean grammar *requires* a following word, and
    /// lands near 10% on the same transcript, where the sample reads as genuinely broken:
    ///
    ///     …네 그러면 제가 ⟂ 계속 코드리뷰를 오전에…
    ///     …일단은 코멘트를 ⟂ 달기는 했어요…
    ///     …진행하려고 합니다. 어떤 ⟂ 테스트 아신거 같아요?
    ///
    /// It still undercounts: a turn ending in a complete clause can be misattributed too, and
    /// nothing here would see it. The number is a floor, not a total.
    static func breaksOffMidSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.split(separator: " ").last else { return false }
        let word = String(last).trimmingCharacters(in: CharacterSet(charactersIn: ".,!?…"))
        guard !word.isEmpty else { return false }

        if danglingWords.contains(word) { return true }
        // The suffix has to hang off something: a bare particle standing alone is already
        // covered above, and treating it as a suffix match would fire on every one-letter word.
        return word.count > 1 && danglingSuffixes.contains { word.hasSuffix($0) }
    }

    // MARK: - Report

    public static func report(
        segments: [TranscriptSegment], spans: [DiarizedSpan] = []
    ) -> Report {
        let turns = turns(in: segments)
        var suspects: [Suspect] = []
        if turns.count > 1 {
            for index in 1..<turns.count where breaksOffMidSentence(turns[index - 1].text) {
                let previous = turns[index - 1]
                let next = turns[index]
                suspects.append(
                    Suspect(
                        at: previous.range.end,
                        from: previous.speakerID, to: next.speakerID,
                        before: String(previous.text.suffix(30)),
                        after: String(next.text.prefix(30)),
                        segmentID: next.firstSegmentID))
            }
        }

        let durations = turns.map(\.range.duration).sorted()
        return Report(
            turns: turns.count,
            transitions: max(0, turns.count - 1),
            suspects: suspects,
            shortSpans: spans.filter { $0.range.duration <= 2 }.count,
            spans: spans.count,
            medianTurnDuration: durations.isEmpty ? 0 : durations[durations.count / 2])
    }
}
