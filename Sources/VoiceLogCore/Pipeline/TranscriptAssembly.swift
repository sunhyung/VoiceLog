import Foundation

/// Weaves the per-track transcripts into the single chronological document the user reads,
/// and derives the speaker roster that goes with it.
public enum TranscriptAssembly {

    public struct Output: Sendable {
        public var segments: [TranscriptSegment]
        public var speakers: [Speaker]
    }

    /// - Parameters:
    ///   - groups: One array of already speaker-labelled segments per track.
    ///   - localUserName: Display name for the microphone owner.
    /// - Returns: Segments in time order, and the speakers referenced by them.
    public static func combine(
        _ groups: [[TranscriptSegment]],
        localUserName: String,
        embeddingsBySpeakerID: [String: [Float]] = [:]
    ) -> Output {
        let segments =
            groups
            .flatMap { $0 }
            .sorted { lhs, rhs in
                if lhs.range.start != rhs.range.start { return lhs.range.start < rhs.range.start }
                // Both tracks can produce speech at the same instant (people talk over each
                // other). Ordering the local user first makes the output deterministic
                // regardless of which track finished processing first.
                if lhs.track != rhs.track { return lhs.track == .microphone }
                return lhs.range.end < rhs.range.end
            }

        var speakers: [Speaker] = []
        var seen = Set<String>()
        var remoteCount = 0

        for segment in segments where !seen.contains(segment.speakerID) {
            seen.insert(segment.speakerID)
            if segment.speakerID == Speaker.localUserID {
                speakers.append(
                    Speaker(
                        id: Speaker.localUserID, displayName: localUserName, track: .microphone,
                        colorIndex: speakers.count))
            } else {
                remoteCount += 1
                speakers.append(
                    Speaker(
                        id: segment.speakerID, displayName: L10n.tr("참석자 %d", remoteCount),
                        track: segment.track, colorIndex: speakers.count,
                        embedding: embeddingsBySpeakerID[segment.speakerID]))
            }
        }

        // The local user reads as "me" and belongs at the top of any legend, even when a
        // remote participant happened to speak first.
        speakers.sort { lhs, rhs in
            if (lhs.id == Speaker.localUserID) != (rhs.id == Speaker.localUserID) {
                return lhs.id == Speaker.localUserID
            }
            return lhs.colorIndex < rhs.colorIndex
        }

        return Output(segments: segments, speakers: speakers)
    }
}
