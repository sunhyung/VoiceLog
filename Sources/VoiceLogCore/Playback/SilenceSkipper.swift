import Foundation

/// Computes speech intervals from a recording's transcript segments so playback can skip
/// long silent stretches automatically without decoding audio energy on the fly.
public enum SilenceSkipper {

    /// Gaps shorter than this are left untouched so natural conversational pauses stay intact.
    public static let defaultMinimumGap: TimeInterval = 1.5

    /// Lands slightly before the next spoken word so the opening syllable is never clipped.
    public static let defaultLeadIn: TimeInterval = 0.15

    /// Merges overlapping or nearly-contiguous segments into sorted speech intervals.
    public static func speechIntervals(
        from segments: [TranscriptSegment],
        track: AudioTrack? = nil,
        mergeTolerance: TimeInterval = 0.35
    ) -> [TimeRange] {
        let filtered =
            track == nil
            ? segments
            : segments.filter { $0.track == track }
        let sorted = filtered
            .map(\.range)
            .filter { $0.duration > 0 }
            .sorted { $0.start < $1.start }

        guard var current = sorted.first else { return [] }
        var merged: [TimeRange] = []
        for next in sorted.dropFirst() {
            if next.start <= current.end + mergeTolerance {
                current = TimeRange(start: current.start, end: max(current.end, next.end))
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    /// If `currentTime` sits inside a silent gap at least `minimumGap` long before the next
    /// speech interval, returns the target timestamp to jump to; otherwise returns `nil`.
    public static func skipTarget(
        at currentTime: TimeInterval,
        intervals: [TimeRange],
        minimumGap: TimeInterval = defaultMinimumGap,
        leadIn: TimeInterval = defaultLeadIn
    ) -> TimeInterval? {
        guard !intervals.isEmpty else { return nil }

        // Currently inside speech -> never skip.
        for interval in intervals {
            if currentTime >= interval.start - leadIn && currentTime <= interval.end {
                return nil
            }
        }

        // Find the next speech interval strictly ahead of `currentTime`.
        guard let next = intervals.first(where: { $0.start > currentTime }) else {
            return nil
        }

        let remainingSilence = next.start - currentTime
        guard remainingSilence >= minimumGap else { return nil }

        let target = max(currentTime, next.start - leadIn)
        return target > currentTime + 0.1 ? target : nil
    }
}
