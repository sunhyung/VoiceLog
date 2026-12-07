import Foundation

/// Talk-time and turn metrics for a single speaker in a recording.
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

    public init(
        speakerID: String,
        displayName: String,
        colorIndex: Int,
        spokenDuration: TimeInterval,
        share: Double,
        turnCount: Int,
        wordCount: Int,
        averageTurnDuration: TimeInterval
    ) {
        self.speakerID = speakerID
        self.displayName = displayName
        self.colorIndex = colorIndex
        self.spokenDuration = spokenDuration
        self.share = share
        self.turnCount = turnCount
        self.wordCount = wordCount
        self.averageTurnDuration = averageTurnDuration
    }
}

/// Speaker talk-ratio breakdown and speaking-density metrics for a recording.
public struct MeetingInsights: Equatable, Sendable {
    public let totalSpokenDuration: TimeInterval
    /// Ratio of spoken duration to overall recording duration (`0…1`, clamped).
    public let speakingRatio: Double
    public let totalTurns: Int
    public let longestTurnDuration: TimeInterval
    /// Speakers ordered by `spokenDuration` descending.
    public let speakers: [SpeakerTalkStats]

    public var isEmpty: Bool { speakers.isEmpty }
    public var totalWords: Int { speakers.reduce(0) { $0 + $1.wordCount } }

    public static func analyze(_ recording: Recording) -> MeetingInsights {
        guard !recording.segments.isEmpty else {
            return MeetingInsights(
                totalSpokenDuration: 0,
                speakingRatio: 0,
                totalTurns: 0,
                longestTurnDuration: 0,
                speakers: [])
        }

        struct Accumulator {
            var duration: TimeInterval = 0
            var turns: Int = 0
            var words: Int = 0
        }

        var map: [String: Accumulator] = [:]
        var previousSpeakerID: String?
        var currentTurnDuration: TimeInterval = 0
        var longestTurn: TimeInterval = 0
        var totalTurns = 0

        for segment in recording.segments {
            let segDur = max(0, segment.range.duration)
            let words = segment.text.split { $0.isWhitespace || $0.isNewline }.count
            var acc = map[segment.speakerID] ?? Accumulator()
            acc.duration += segDur
            acc.words += words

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

        let totalSpoken = map.values.reduce(0) { $0 + $1.duration }
        let speakingRatio: Double =
            recording.duration > 0
            ? min(1.0, max(0.0, totalSpoken / recording.duration))
            : (totalSpoken > 0 ? 1.0 : 0.0)

        let stats: [SpeakerTalkStats] = map.map { speakerID, acc in
            let speaker = recording.speaker(withID: speakerID)
            let share = totalSpoken > 0 ? acc.duration / totalSpoken : 0
            let avgTurn = acc.turns > 0 ? acc.duration / Double(acc.turns) : 0
            return SpeakerTalkStats(
                speakerID: speakerID,
                displayName: speaker?.displayName ?? recording.displayName(forSpeakerID: speakerID),
                colorIndex: speaker?.colorIndex ?? 0,
                spokenDuration: acc.duration,
                share: share,
                turnCount: acc.turns,
                wordCount: acc.words,
                averageTurnDuration: avgTurn)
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
            speakers: stats)
    }
}
