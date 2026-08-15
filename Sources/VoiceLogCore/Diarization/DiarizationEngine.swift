import FluidAudio
import Foundation
import OSLog

/// Answers "who spoke when" for one audio track.
///
/// Wraps FluidAudio's offline pipeline (pyannote segmentation → WeSpeaker embeddings →
/// VBx clustering, all on the Neural Engine). The offline pipeline is used rather than the
/// streaming one because VoiceLog diarizes after the meeting ends, where seeing the whole
/// recording at once gives markedly better speaker separation than a sliding window can.
///
/// Model bundles (~100 MB) download from Hugging Face on first use and are cached by
/// FluidAudio under Application Support.
///
/// - Important: This is a class rather than an actor because `OfflineDiarizerManager` is a
///   non-`Sendable` class whose methods are nonisolated; owning it inside an actor would mean
///   handing actor-isolated state to nonisolated code on every call. It guards its own Core ML
///   state internally, but **one instance must not be driven from two tasks at once**.
///   ``MeetingProcessor`` is an actor and calls these methods sequentially.
public final class DiarizationEngine: @unchecked Sendable {

    private let manager: OfflineDiarizerManager
    private let log = Logger(subsystem: "app.voicelog", category: "DiarizationEngine")

    /// Measured on a real 63.7-minute seven-speaker meeting, which is what the figures below
    /// refer to. The short version: the speaker count is not discovered here, it is dictated.
    /// What you constrain is what you get, and constraining nothing gets one speaker.
    ///
    /// - Parameter expectedSpeakers: How many people were in the room, when the user knows.
    ///   Left `nil`, the clusterer decides for itself — and it decided *one*, having segmented
    ///   the audio into 458 spans and then put every one of them on the same person. This is
    ///   the only parameter here observed to fix that: given 7, it returns 7.
    /// - Parameter minSpeakers: **Ignored by the offline pipeline.** 2, 3 and 5 each came back
    ///   with one speaker and 458 spans, identical to passing nothing at all. The bound is
    ///   resolved by `SpeakerCountConstraints` and then not enforced.
    /// - Parameter maxSpeakers: Honoured, but as a target rather than a ceiling — 10 returned
    ///   exactly 10 speakers. Useful for probing, misleading as a safety net, since it cannot
    ///   be set loosely and left alone.
    /// - Parameter clusteringThreshold: Euclidean distance between unit-normalized embeddings,
    ///   below which two voices count as the same person. It does reach the clusterer, but only
    ///   seeds the agglomerative pass that *initialises* VBx; VBx then re-clusters, and with no
    ///   speaker-count constraint it converges to one speaker from any initialisation. Swept
    ///   0.20 → 0.60 in eight steps, every run was identical. Do not reach for this to separate
    ///   speakers that were merged — set `expectedSpeakers` instead.
    public init(
        expectedSpeakers: Int? = nil,
        minSpeakers: Int? = nil,
        maxSpeakers: Int? = nil,
        clusteringThreshold: Double? = nil,
        minSegmentDuration: Double? = nil,
        warmStartFa: Double? = nil,
        warmStartFb: Double? = nil
    ) {
        var config = OfflineDiarizerConfig.default
        config.clustering.numSpeakers = expectedSpeakers
        config.clustering.minSpeakers = minSpeakers
        config.clustering.maxSpeakers = maxSpeakers
        if let clusteringThreshold { config.clustering.threshold = clusteringThreshold }
        if let minSegmentDuration {
            config.embedding.minSegmentDurationSeconds = minSegmentDuration
        }
        if let warmStartFa { config.clustering.warmStartFa = warmStartFa }
        if let warmStartFb { config.clustering.warmStartFb = warmStartFb }
        self.manager = OfflineDiarizerManager(config: config)
    }

    /// Downloads and compiles the Core ML bundles if they are not cached yet.
    ///
    /// Worth calling ahead of a recording: the first-run download is large enough that doing
    /// it when the user stops recording would look like a hang.
    public func prepareModels() async throws {
        try await manager.prepareModels()
    }

    /// - Parameters:
    ///   - fileURL: A mono 16 kHz WAV track, as written by ``TrackWriter``.
    ///   - speakerIDPrefix: Prefix for generated speaker identifiers, e.g. `"system"` yields
    ///     `system-1`, `system-2`, …
    ///   - onProgress: Fraction complete, 0…1. Called on an unspecified executor.
    /// - Returns: Speaker spans in chronological order, with stable identifiers.
    public func diarize(
        fileURL: URL,
        speakerIDPrefix: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> [DiarizedSpan] {
        let result = try await manager.process(fileURL) { processed, total in
            guard total > 0 else { return }
            onProgress?(Double(processed) / Double(total))
        }

        let ordered = result.segments.sorted { $0.startTimeSeconds < $1.startTimeSeconds }

        // FluidAudio's raw labels ("Speaker_3") reflect clustering order, which is arbitrary.
        // Renumber by first appearance so the transcript reads 1, 2, 3… down the page.
        var labels: [String: String] = [:]
        var spans: [DiarizedSpan] = []
        spans.reserveCapacity(ordered.count)

        for segment in ordered {
            let label: String
            if let existing = labels[segment.speakerId] {
                label = existing
            } else {
                label = "\(speakerIDPrefix)-\(labels.count + 1)"
                labels[segment.speakerId] = label
            }
            spans.append(
                DiarizedSpan(
                    speakerID: label,
                    range: TimeRange(
                        start: TimeInterval(segment.startTimeSeconds),
                        end: TimeInterval(segment.endTimeSeconds))))
        }

        log.info(
            "Diarized \(fileURL.lastPathComponent): \(labels.count) speaker(s), \(spans.count) span(s)."
        )
        return spans
    }
}
