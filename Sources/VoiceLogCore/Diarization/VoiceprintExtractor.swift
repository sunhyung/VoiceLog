import AVFoundation
import Foundation

/// Extracts a single speaker's WeSpeaker voiceprint embedding on demand from an existing
/// recording's stored audio track without modifying or re-running the transcript.
///
/// This makes voiceprint enrollment work seamlessly on:
/// - Recordings created before v1.1.0 (which have no cached `Speaker.embedding`)
/// - Manually added speakers (`assigningNewSpeaker`)
/// - The local user's microphone track (`"나"`), enabling automatic recognition of the user
///   in future single-mic in-person meetings.
public enum VoiceprintExtractor {

    /// Minimum total speech required to extract a reliable voiceprint.
    public static let minimumSpeechDuration: TimeInterval = 1.5

    /// Upper bound on extracted audio length: 30 seconds of a speaker's clearest turns is
    /// plenty for a stable WeSpeaker centroid while running in ~1 second on Apple Silicon.
    public static let targetClipDuration: TimeInterval = 30.0

    /// Picks the cleanest, longest spoken ranges for `speakerID` up to `maxDuration`,
    /// returned in chronological order.
    public static func selectRanges(
        forSpeakerID speakerID: String,
        in segments: [TranscriptSegment],
        maxDuration: TimeInterval = targetClipDuration
    ) -> [TimeRange] {
        let candidates = segments
            .filter { $0.speakerID == speakerID && $0.range.duration >= 0.25 }
            .sorted { lhs, rhs in
                if lhs.range.duration != rhs.range.duration {
                    return lhs.range.duration > rhs.range.duration
                }
                return lhs.range.start < rhs.range.start
            }

        var chosen: [TimeRange] = []
        var accumulated: TimeInterval = 0
        for segment in candidates {
            let remaining = maxDuration - accumulated
            guard remaining > 0.25 else { break }
            if segment.range.duration <= remaining {
                chosen.append(segment.range)
                accumulated += segment.range.duration
            } else {
                chosen.append(
                    TimeRange(
                        start: segment.range.start,
                        end: segment.range.start + remaining))
                accumulated += remaining
                break
            }
        }
        return chosen.sorted { $0.start < $1.start }
    }

    /// Concatenates the audio slices specified by `ranges` from a canonical WAV at `sourceURL`
    /// into a new WAV at `outputURL`, returning the total duration written.
    @discardableResult
    public static func writeSpeakerClip(
        from sourceURL: URL,
        ranges: [TimeRange],
        to outputURL: URL
    ) throws -> TimeInterval {
        let reader = try AVAudioFile(forReading: sourceURL)
        let format = reader.processingFormat
        let sampleRate = format.sampleRate
        let totalFrames = reader.length
        guard sampleRate > 0, totalFrames > 0 else { return 0 }

        var writtenFrames: AVAudioFrameCount = 0
        do {
            let writer = try AVAudioFile(
                forWriting: outputURL,
                settings: format.settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved)

            let chunkSize: AVAudioFrameCount = 32_768
            for range in ranges {
                let startFrame = AVAudioFramePosition(max(0, range.start * sampleRate))
                let endFrame = min(
                    totalFrames, AVAudioFramePosition(max(0, range.end * sampleRate)))
                guard endFrame > startFrame else { continue }

                reader.framePosition = startFrame
                var remaining = AVAudioFrameCount(endFrame - startFrame)
                while remaining > 0 {
                    let count = min(remaining, chunkSize)
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)
                    else { break }
                    try reader.read(into: buffer, frameCount: count)
                    guard buffer.frameLength > 0 else { break }
                    try writer.write(from: buffer)
                    writtenFrames += buffer.frameLength
                    remaining -= buffer.frameLength
                }
            }
        }

        return Double(writtenFrames) / sampleRate
    }

    /// Extracts an L2-normalized WeSpeaker embedding for `speakerID` from `trackURL`.
    /// Returns `nil` if the speaker has less than ``minimumSpeechDuration`` seconds of audio.
    public static func extractEmbedding(
        forSpeakerID speakerID: String,
        in recording: Recording,
        trackURL: URL
    ) async throws -> [Float]? {
        let ranges = selectRanges(forSpeakerID: speakerID, in: recording.segments)
        let selectedDuration = ranges.reduce(0) { $0 + $1.duration }
        guard selectedDuration >= minimumSpeechDuration else { return nil }

        var tempURLs: [URL] = []
        defer {
            for temp in tempURLs { try? FileManager.default.removeItem(at: temp) }
        }

        let canonicalURL: URL
        if trackURL.pathExtension.lowercased() == "wav" {
            canonicalURL = trackURL
        } else {
            let decoded = FileManager.default.temporaryDirectory
                .appendingPathComponent("voicelog_vp_src_\(UUID().uuidString).wav")
            try await MediaImporter.convertToCanonicalTrack(from: trackURL, to: decoded)
            tempURLs.append(decoded)
            canonicalURL = decoded
        }

        let clipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_vp_clip_\(UUID().uuidString).wav")
        tempURLs.append(clipURL)

        let writtenDuration = try writeSpeakerClip(from: canonicalURL, ranges: ranges, to: clipURL)
        guard writtenDuration >= minimumSpeechDuration else { return nil }

        let engine = DiarizationEngine(expectedSpeakers: 1)
        try await engine.prepareModels()
        let output = try await engine.diarizeWithEmbeddings(
            fileURL: clipURL, speakerIDPrefix: "enroll")
        return output.embeddingsBySpeakerID.values.first
    }
}
