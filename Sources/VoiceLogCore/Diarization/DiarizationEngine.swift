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
/// ## FluidAudio 0.18.6+ (#802)
///
/// VoiceLog runs on FluidAudio 0.18.6+, which carries FluidInference/FluidAudio#802:
///
/// 1. **`clusteringThreshold` is a true Euclidean distance** applied directly as the dendrogram
///    cut (matching pyannote), so larger values merge *more* and yield *fewer* speakers.
/// 2. **Automatic speaker count no longer collapses to one speaker.** Stock `OfflineDiarizerConfig.default`
///    separates multi-speaker meetings cleanly without needing a non-default threshold.
/// 3. **`minSpeakers` and `maxSpeakers` are enforced bounds** (lower/upper limits rather than
///    ignored or forced targets).
/// 4. **``SpeakerSeparationNote/collapsedToOneSpeaker``** remains as a safety net for genuine
///    single-cluster collapses, though it fires far less often now.
///
/// The per-hour mid-sentence transition rate (~30/hr on a 63.7-minute 7-speaker meeting) is
/// unchanged across versions, so hand-correction (``Recording/assigningSpeaker(withID:toSegmentWithID:)``)
/// and suspect-transition walking remain first-class features.
///
/// Note on embeddings: mean embeddings in `speakerDatabase` are averaged from unit chunk embeddings
/// without re-normalizing, so ``diarizeWithEmbeddings(fileURL:speakerIDPrefix:onProgress:)`` always
/// L2-normalizes each speaker centroid before returning it.
///
/// - Important: This is a class rather than an actor because `OfflineDiarizerManager` is a
///   non-`Sendable` class whose methods are nonisolated; owning it inside an actor would mean
///   handing actor-isolated state to nonisolated code on every call. It guards its own Core ML
///   state internally, but **one instance must not be driven from two tasks at once**.
///   ``MeetingProcessor`` is an actor and calls these methods sequentially.
public final class DiarizationEngine: @unchecked Sendable {

    private let manager: OfflineDiarizerManager
    private let log = Logger(subsystem: "app.voicelog", category: "DiarizationEngine")

    /// - Parameters:
    ///   - expectedSpeakers: Exact speaker count when the user knows how many people attended,
    ///     or `nil` to let FluidAudio's automatic clustering decide.
    ///   - minSpeakers: Optional lower bound on detected speakers (enforced in FluidAudio 0.18.6+).
    ///   - maxSpeakers: Optional upper bound on detected speakers (enforced in FluidAudio 0.18.6+).
    ///   - clusteringThreshold: Optional Euclidean dendrogram cut distance (larger merges more and
    ///     produces fewer speakers). Leave `nil` for FluidAudio's stock default.
    ///   - minSegmentDuration: Minimum segment length (seconds) used for speaker embeddings.
    ///   - warmStartFa: Optional VBx warm-start acoustic scale (`Fa`).
    ///   - warmStartFb: Optional VBx warm-start speaker regularization (`Fb`).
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

    /// Result of diarizing one track, pairing chronological spans with L2-normalized per-speaker
    /// WeSpeaker embeddings keyed by VoiceLog's renumbered speaker IDs.
    public struct DiarizationOutput: Sendable {
        public let spans: [DiarizedSpan]
        public let embeddingsBySpeakerID: [String: [Float]]

        public init(spans: [DiarizedSpan], embeddingsBySpeakerID: [String: [Float]] = [:]) {
            self.spans = spans
            self.embeddingsBySpeakerID = embeddingsBySpeakerID
        }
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
        try await diarizeWithEmbeddings(
            fileURL: fileURL, speakerIDPrefix: speakerIDPrefix, onProgress: onProgress
        ).spans
    }

    /// Diarizes `fileURL` and returns both chronological spans and L2-normalized embeddings
    /// per speaker from FluidAudio's `speakerDatabase`.
    public func diarizeWithEmbeddings(
        fileURL: URL,
        speakerIDPrefix: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DiarizationOutput {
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

        // Normalize per-speaker mean embeddings (FluidAudio averages unit chunk embeddings
        // without re-normalizing the centroid).
        var embeddingsBySpeakerID: [String: [Float]] = [:]
        if let database = result.speakerDatabase {
            for (rawID, normalizedLabel) in labels {
                if let rawEmbedding = database[rawID],
                    let unit = VoiceprintMath.normalize(rawEmbedding)
                {
                    embeddingsBySpeakerID[normalizedLabel] = unit
                }
            }
        }

        log.info(
            "Diarized \(fileURL.lastPathComponent): \(labels.count) speaker(s), \(spans.count) span(s), \(embeddingsBySpeakerID.count) embedding(s)."
        )
        return DiarizationOutput(spans: spans, embeddingsBySpeakerID: embeddingsBySpeakerID)
    }
}
