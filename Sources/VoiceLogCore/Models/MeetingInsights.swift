import Foundation

/// Talk-time, turn, pacing, and speech-coaching metrics for a single speaker in a recording.
public struct SpeakerTalkStats: Identifiable, Equatable, Sendable {
    public var id: String { speakerID }
    public let speakerID: String
    public let displayName: String
    public let colorIndex: Int
    public let spokenDuration: TimeInterval
    /// Fraction of total spoken time (`0…1`).
    public let share: Double
    /// Consecutive runs of segments by this speaker.
    public let turnCount: Int
    public let wordCount: Int
    public let averageTurnDuration: TimeInterval
    /// Words per minute across this speaker's spoken duration (`0` if spoken time < 3s).
    public let wordsPerMinute: Double
    /// Count of detected Korean/English filler words (e.g. "음", "어", "그니까", "um", "uh").
    public let fillerWordCount: Int
    /// Number of times this speaker started speaking while another speaker was still talking.
    public let interruptionCount: Int

    public init(
        speakerID: String,
        displayName: String,
        colorIndex: Int,
        spokenDuration: TimeInterval,
        share: Double,
        turnCount: Int,
        wordCount: Int,
        averageTurnDuration: TimeInterval,
        wordsPerMinute: Double = 0,
        fillerWordCount: Int = 0,
        interruptionCount: Int = 0
    ) {
        self.speakerID = speakerID
        self.displayName = displayName
        self.colorIndex = colorIndex
        self.spokenDuration = spokenDuration
        self.share = share
        self.turnCount = turnCount
        self.wordCount = wordCount
        self.averageTurnDuration = averageTurnDuration
        self.wordsPerMinute = wordsPerMinute
        self.fillerWordCount = fillerWordCount
        self.interruptionCount = interruptionCount
    }
}

/// Speaker talk-ratio breakdown, pacing, filler-word, and overlap metrics for a recording.
public struct MeetingInsights: Equatable, Sendable {
    public let totalSpokenDuration: TimeInterval
    /// Ratio of spoken duration to overall recording duration (`0…1`, clamped).
    public let speakingRatio: Double
    public let totalTurns: Int
    public let longestTurnDuration: TimeInterval
    /// Number of cross-speaker overlapping turns (>= 0.3s overlap).
    public let overlapCount: Int
    /// Speakers ordered by `spokenDuration` descending.
    public let speakers: [SpeakerTalkStats]

    public var isEmpty: Bool { speakers.isEmpty }
    public var totalWords: Int { speakers.reduce(0) { $0 + $1.wordCount } }
    public var totalFillerWords: Int { speakers.reduce(0) { $0 + $1.fillerWordCount } }
    public var averageWordsPerMinute: Double {
        guard totalSpokenDuration >= 3 else { return 0 }
        return Double(totalWords) / (totalSpokenDuration / 60.0)
    }

    /// Minimum overlapping seconds between two different speakers to count as a speech overlap.
    private static let minimumOverlapSeconds: TimeInterval = 0.3

    public static func analyze(_ recording: Recording) -> MeetingInsights {
        guard !recording.segments.isEmpty else {
            return MeetingInsights(
                totalSpokenDuration: 0,
                speakingRatio: 0,
                totalTurns: 0,
                longestTurnDuration: 0,
                overlapCount: 0,
                speakers: [])
        }

        struct Accumulator {
            var duration: TimeInterval = 0
            var turns: Int = 0
            var words: Int = 0
            var fillers: Int = 0
            var interruptions: Int = 0
        }

        var map: [String: Accumulator] = [:]
        var previousSpeakerID: String?
        var currentTurnDuration: TimeInterval = 0
        var longestTurn: TimeInterval = 0
        var totalTurns = 0

        for segment in recording.segments {
            let segDur = max(0, segment.range.duration)
            let words = segment.text.split { $0.isWhitespace || $0.isNewline }.count
            let fillers = countFillerWords(in: segment.text)
            var acc = map[segment.speakerID] ?? Accumulator()
            acc.duration += segDur
            acc.words += words
            acc.fillers += fillers

            if segment.speakerID != previousSpeakerID {
                if currentTurnDuration > longestTurn { longestTurn = currentTurnDuration }
                acc.turns += 1
                totalTurns += 1
                currentTurnDuration = segDur
                previousSpeakerID = segment.speakerID
            } else {
                currentTurnDuration += segDur
            }
            map[segment.speakerID] = acc
        }
        if currentTurnDuration > longestTurn { longestTurn = currentTurnDuration }

        // Detect cross-speaker overlaps using time-sorted segments.
        let sortedByStart = recording.segments.sorted { $0.range.start < $1.range.start }
        var overlapCount = 0
        var activeEnd: TimeInterval = 0
        var activeSpeakerID: String?

        for segment in sortedByStart {
            if let prevSpeaker = activeSpeakerID,
                prevSpeaker != segment.speakerID,
                activeEnd - segment.range.start >= minimumOverlapSeconds
            {
                overlapCount += 1
                var acc = map[segment.speakerID] ?? Accumulator()
                acc.interruptions += 1
                map[segment.speakerID] = acc
            }
            if segment.range.end > activeEnd {
                activeEnd = segment.range.end
                activeSpeakerID = segment.speakerID
            }
        }

        let totalSpoken = map.values.reduce(0) { $0 + $1.duration }
        let speakingRatio: Double =
            recording.duration > 0
            ? min(1.0, max(0.0, totalSpoken / recording.duration))
            : (totalSpoken > 0 ? 1.0 : 0.0)

        let stats: [SpeakerTalkStats] = map.map { speakerID, acc in
            let speaker = recording.speaker(withID: speakerID)
            let share = totalSpoken > 0 ? acc.duration / totalSpoken : 0
            let avgTurn = acc.turns > 0 ? acc.duration / Double(acc.turns) : 0
            let wpm = acc.duration >= 3 ? Double(acc.words) / (acc.duration / 60.0) : 0
            return SpeakerTalkStats(
                speakerID: speakerID,
                displayName: speaker?.displayName ?? recording.displayName(forSpeakerID: speakerID),
                colorIndex: speaker?.colorIndex ?? 0,
                spokenDuration: acc.duration,
                share: share,
                turnCount: acc.turns,
                wordCount: acc.words,
                averageTurnDuration: avgTurn,
                wordsPerMinute: wpm,
                fillerWordCount: acc.fillers,
                interruptionCount: acc.interruptions)
        }
        .sorted { lhs, rhs in
            if lhs.spokenDuration != rhs.spokenDuration {
                return lhs.spokenDuration > rhs.spokenDuration
            }
            return lhs.colorIndex < rhs.colorIndex
        }

        return MeetingInsights(
            totalSpokenDuration: totalSpoken,
            speakingRatio: speakingRatio,
            totalTurns: totalTurns,
            longestTurnDuration: longestTurn,
            overlapCount: overlapCount,
            speakers: stats)
    }

    // MARK: - Filler Word Counter (Korean & English)

    private static let singleTokenFillers: Set<String> = [
        // Korean spoken fillers
        "음", "음음", "어", "어어", "에", "아", "그니까", "그러니까", "약간", "뭐지", "저기",
        "있잖아", "있잖아요", "막",
        // English spoken fillers
        "um", "uh", "erm", "hmm", "basically", "literally", "actually",
    ]

    private static let bigramFillers: [(String, String)] = [
        ("you", "know"),
        ("kind", "of"),
        ("sort", "of"),
        ("i", "mean"),
    ]

    /// Counts common Korean and English filler words in `text` (case- and punctuation-insensitive).
    public static func countFillerWords(in text: String) -> Int {
        let trimChars = CharacterSet.punctuationCharacters.union(.symbols)
        let tokens = text
            .lowercased()
            .split { $0.isWhitespace || $0.isNewline }
            .map { String($0).trimmingCharacters(in: trimChars) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else { return 0 }

        var count = 0
        var i = 0
        while i < tokens.count {
            if i + 1 < tokens.count {
                let pair = (tokens[i], tokens[i + 1])
                if bigramFillers.contains(where: { $0.0 == pair.0 && $0.1 == pair.1 }) {
                    count += 1
                    i += 2
                    continue
                }
            }
            if singleTokenFillers.contains(tokens[i]) {
                count += 1
            }
            i += 1
        }
        return count
    }
}
