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
/// ## Upgrading FluidAudio past 0.15.5
///
/// Every figure in this file was measured against 0.15.5, and FluidInference/FluidAudio#802
/// (fixing #801) invalidates most of them. **It merged on 2026-08-19** and is not in a release
/// yet, which is why `Package.swift` now pins the version exactly — otherwise the next release
/// would arrive through a routine `swift package update` and change how every recording is
/// split into speakers, with nothing failing to announce it.
///
/// The findings below come from building this app against merged `main` and re-running the
/// 63.7-minute meeting, so they describe what will actually arrive rather than what a branch
/// promised.
///
/// 1. **`clusteringThreshold` changes meaning.** It becomes a Euclidean distance applied
///    directly as the dendrogram cut — as pyannote does, and as the field was always
///    documented — so larger merges *more* and yields *fewer* speakers, the reverse of today.
///    Old values map by `sqrt(2 - 2·old)`; on that branch 0.894 reproduced today's 0.6
///    exactly, which is how the mapping was confirmed here. **Every threshold number in this
///    file becomes wrong**, along with the curve in `voicelog-eval`'s usage text and the note
///    on `MeetingProcessor.init`.
/// 2. **The collapse to one speaker goes away.** Stock config returned 6 speakers against a
///    true 7, where 0.15.5 returns 1. If that holds on other recordings it also settles
///    whether this app should ship a non-default threshold: it should not.
///
///    But that is the whole of the win for anyone who fills in the attendee count, which is
///    what this app tells people to do. Asked for 7, merged `main` and 0.15.5 produce
///    byte-identical spans and the same 30 sentence-cutting transitions. The upgrade rescues
///    the automatic path; it does not improve the guided one.
/// 3. **`minSpeakers` starts working and `maxSpeakers` becomes a real ceiling.** 8 returned 8,
///    and 3 returned 3 rather than pegging. The parameter notes below say the opposite and
///    will need rewriting.
/// 4. **``SpeakerSeparationNote/collapsedToOneSpeaker`` gets rare.** The detection stays
///    correct — one speaker on a long unconstrained run is still worth questioning — but the
///    failure that motivated it largely disappears, so do not read its silence as a bug.
///
/// One thing survived the fix, reported upstream and unanswered: asking for a count the
/// clusterer already believes it has is silently ignored, because the constraint compares
/// against `VBxOutput.activeClusterCount` while the count this app displays comes from the
/// centroids left after assignment. The two can differ — 5 against a displayed 3.
///
/// ## What none of these settings fix
///
/// Speaker *count* is settable. Where the boundaries land is not. Measured on the same meeting
/// with ``TranscriptAttribution``, counting speaker changes that cut a sentence in half:
///
/// | changed | range tried | sentence-cutting transitions |
/// |---|---|---|
/// | `expectedSpeakers` | 5 / 7 / 9 | 21 / 30 / 36 — a flat 16–17% of transitions |
/// | `minSegmentDuration` | 0.5 → 3.0 | 36 / 30 / 32 / 27 / 31 |
/// | library version | 0.15.5 / #802 | 30 / 30 |
///
/// The count sits near 30 an hour and nothing moves it. This flatness is trustworthy in a way
/// an earlier one was not: the same `minSegmentDuration` sweep visibly changes span structure,
/// taking spans of two seconds or less from 41% of the total down to 0%, so the knob plainly
/// reaches the pipeline. It reaches it and the outcome does not care.
///
/// That also retired a theory worth recording. Eleven of the first eighteen suspect
/// transitions had a span of a second or two sitting right on them, which read as an obvious
/// cause — until raising `minSegmentDuration` removed every short span and left the count at
/// 31. Correlation, not cause.
///
/// The practical consequence is that hand-correction is not a nicety here. An hour of meeting
/// needs roughly thirty speaker fixes no matter how this is configured, which is what
/// ``Recording/assigningSpeaker(withID:toSegmentWithID:)`` exists for.
///
/// ## The speakers themselves are not trustworthy either
///
/// Asked for seven on that meeting it returns seven, but they are not seven people. Reading the
/// per-chunk embeddings behind `DiarizationResult.speakerDatabase`, two clusters overlap:
///
/// | pair | distance between | spread within each |
/// |---|---|---|
/// | the two largest speakers | 0.723 | 0.735 and 0.628 |
/// | every other pair | 1.20 and up | — |
///
/// Two clouds sitting closer to each other than their own members sit to one another are one
/// voice split in half, and this pair is exactly the two speakers holding the most audio — 42%
/// of all chunks between them. Diarization finds six voices in that room and, told to produce
/// seven, divides the loudest. The upstream rewrite agrees: its auto mode also returns six.
///
/// So the attendee count does not recover a quiet participant. It splits a talkative one and
/// reports the number that was asked for, which looks like success. Worth remembering before
/// trusting the speaker list for anything beyond labelling this one transcript — ``Speaker``
/// records why voiceprints across meetings are not built on it.
///
/// Merged `main` changes this, and it is the one place the upgrade buys something the attendee
/// count cannot. Left to decide for itself there, no pair overlaps any more: the closest two
/// clusters sit 1.064 apart against spreads of 0.694 and 1.046, where 0.15.5 asked for seven
/// and produced a pair at 0.723 against spreads of 0.735 and 0.628. Six speakers, none of them
/// a split of another.
///
/// That matters beyond this file. ``Speaker`` records that voiceprints across meetings were
/// shelved because enrolling from these clusters would make a wrong identity permanent — and
/// this is the condition it named. On the automatic path it now holds. Worth re-reading that
/// note when the release lands, with one caveat: six is still not seven, so a quiet
/// participant is being missed rather than mislabelled.
///
/// One smaller thing found the same way: the mean embeddings in `speakerDatabase` are *not*
/// re-normalized. Per-chunk embeddings are exactly unit length, but averaging them leaves norms
/// of 0.641 to 0.895, so Euclidean distances between speakers come out unevenly scaled.
/// Anything comparing them has to normalize first.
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
    /// refer to.
    ///
    /// - Parameter expectedSpeakers: How many people were in the room, when the user knows.
    ///   Left `nil` on that meeting the clusterer decided *one*, having segmented the audio
    ///   into 458 spans and then put every one of them on the same person. Given 7 it returns
    ///   7, which makes this the surest lever — but not the only one; see
    ///   `clusteringThreshold`.
    /// - Parameter minSpeakers: **Ignored by the offline pipeline.** 2, 3 and 5 each came back
    ///   with one speaker and 458 spans, identical to passing nothing at all. The bound is
    ///   resolved by `SpeakerCountConstraints` and then not enforced.
    /// - Parameter maxSpeakers: Honoured, but as a target rather than a ceiling — 10 returned
    ///   exactly 10 speakers. Useful for probing, misleading as a safety net, since it cannot
    ///   be set loosely and left alone.
    /// - Parameter clusteringThreshold: A **cosine similarity**, despite the library documenting
    ///   the field as a Euclidean distance: `AHCClustering.cluster` names the parameter
    ///   `similarity` and converts it with `sqrt(2 - 2·cos)`, so raising it makes merging
    ///   *harder* and produces *more* speakers. The direction is the opposite of what the name
    ///   suggests, and anything above 1.0 is clamped.
    ///
    ///   It works, and the default sits one step below a cliff. On that meeting: 0.65 and below
    ///   gave one speaker, 0.68 gave three, 0.72 through 0.80 gave six, 0.85 gave five, and
    ///   0.90 upward settled at four. The library default is 0.6 — inside the collapsed region.
    ///
    ///   An earlier note here said this parameter changed nothing, on a sweep of 0.20 → 0.60.
    ///   That range lies entirely inside the collapsed region: the runs agreeing meant the
    ///   sweep never left it, not that the knob was inert. Sweeping a parameter away from the
    ///   interesting direction and reading the flat result as "no effect" is the mistake that
    ///   note recorded, and it is worth more than the datum.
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
