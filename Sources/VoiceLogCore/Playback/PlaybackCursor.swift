import Foundation

/// Maps a playhead position onto the transcript.
///
/// Kept apart from the player so that "which line am I hearing?" is answerable without an audio
/// file, a main actor, or a running clock — it is arithmetic over spans, and the awkward cases
/// (silence, overlapping diarizer output, an edited transcript that is no longer sorted) are
/// easier to get right, and to keep right, when they can be stated as plain inputs.
public enum PlaybackCursor {
    /// How far into a segment "go back" stops meaning *the previous line* and starts meaning
    /// *this line again*. Matches the convention every music player uses.
    public static let restartThreshold: TimeInterval = 1.0

    /// The segment being heard at `time` on `track` (or across all tracks when `track == nil`),
    /// or `nil` during silence.
    ///
    /// Only one segment is ever returned. Where the diarizer hands back spans that overlap, the
    /// one that began most recently wins: that is the voice that took over.
    public static func activeSegment(
        in segments: [TranscriptSegment],
        track: AudioTrack?,
        at time: TimeInterval
    ) -> TranscriptSegment? {
        segments
            .filter { (track == nil || $0.track == track) && $0.range.contains(time) }
            .max { $0.range.start < $1.range.start }
    }

    /// The next segment on `track` (or across all tracks when `track == nil`) that begins after
    /// `time`, or `nil` at the end.
    public static func segment(
        after time: TimeInterval,
        in segments: [TranscriptSegment],
        track: AudioTrack?
    ) -> TranscriptSegment? {
        segments
            .filter { (track == nil || $0.track == track) && $0.range.start > time }
            .min { $0.range.start < $1.range.start }
    }

    /// Where "go back" should land from `time`, or `nil` when already at the start.
    ///
    /// Well inside a segment this is that same segment, so the sentence just missed is replayed
    /// rather than skipped over; near its start it is the segment before it.
    public static func segment(
        before time: TimeInterval,
        in segments: [TranscriptSegment],
        track: AudioTrack?
    ) -> TranscriptSegment? {
        let onTrack = track == nil ? segments : segments.filter { $0.track == track }
        let current = activeSegment(in: onTrack, track: track, at: time)
        if let current, time - current.range.start >= restartThreshold {
            return current
        }
        // Step back from where the current segment began, not from the playhead: measuring from
        // the playhead would find that same segment again and the control would do nothing.
        let boundary = current?.range.start ?? time
        return onTrack
            .filter { $0.range.start < boundary }
            .max { $0.range.start < $1.range.start }
    }
}
