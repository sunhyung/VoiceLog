import Foundation
import OSLog

/// Runs a finished recording through transcription, diarization, and merging.
///
/// The two tracks take deliberately different paths. The microphone track needs no diarizer:
/// by construction it contains exactly one person, so every word is the local user. The
/// system track is where the real work happens — one mixed stream holding an unknown number
/// of remote participants — so it gets the full pyannote pipeline.
///
/// Skipping the diarizer on the microphone track is not just an optimisation; it removes the
/// most common source of wrong labels, which is a diarizer splitting one person into two.
public actor MeetingProcessor {

    public enum Stage: String, Sendable {
        case preparingModels
        case transcribingMicrophone
        case transcribingSystemAudio
        case identifyingSpeakers
        case assembling
    }

    public struct Progress: Sendable {
        public var stage: Stage
        /// Overall completion, 0…1.
        public var fraction: Double
    }

    /// Set when the local user speaks in a room with others, so the microphone track is
    /// diarized too instead of being attributed wholly to the local user.
    public var diarizesMicrophoneTrack: Bool

    /// Whether to condition audio with high-pass filtering, normalization, and silence masking.
    public var preprocessesAudio: Bool

    /// Whether to detect and suppress speakerphone acoustic echo between the microphone and
    /// system tracks in online meetings. Has no effect on headphone recordings or single-track
    /// in-person meetings.
    public var suppressesEcho: Bool

    /// Which speech recognizer produces this run's transcript.
    public let engine: TranscriptionEngine

    private let transcriber: any Transcribing
    /// Names and jargon to restore in whatever the recogniser produces.
    private let vocabulary: Vocabulary
    /// Enrolled colleague voiceprints matched against diarized speaker embeddings.
    private let voiceprints: VoiceprintLibrary
    /// Set when diarization gave up on a track, so the caller can say so. Read after `process`.
    public private(set) var speakerSeparationNote: SpeakerSeparationNote?
    private let diarization: DiarizationEngine
    private let log = Logger(subsystem: "app.voicelog", category: "MeetingProcessor")

    /// - Parameter expectedSpeakers: How many people were present, when the user knows. Left
    ///   `nil` the clusterer decides — and on a real 64-minute meeting it decided *one*, having
    ///   split the audio into 458 spans and then merged every one of them together. Saying how
    ///   many people were in the room is the surest lever measured to change that.
    ///
    ///   An earlier version of this note added that lowering the clustering threshold from 0.6
    ///   to 0.2 changed nothing, and took that for the threshold being useless. It is not: the
    ///   value is a cosine similarity, so *lowering* it merges more aggressively and 0.2 is
    ///   further into the same collapse. Raised instead, 0.72 to 0.80 returned six speakers on
    ///   that meeting against a true seven. ``DiarizationEngine`` carries the full curve.
    public init(
        engine: TranscriptionEngine = .whisperLargeV3,
        diarizesMicrophoneTrack: Bool = false,
        vocabulary: Vocabulary = Vocabulary(),
        expectedSpeakers: Int? = nil,
        preprocessesAudio: Bool = true,
        suppressesEcho: Bool = true,
        voiceprints: VoiceprintLibrary = VoiceprintLibrary()
    ) {
        self.engine = engine
        self.transcriber = engine.makeTranscriber()
        self.diarizesMicrophoneTrack = diarizesMicrophoneTrack
        self.vocabulary = vocabulary
        self.expectedSpeakers = expectedSpeakers
        self.preprocessesAudio = preprocessesAudio
        self.suppressesEcho = suppressesEcho
        self.voiceprints = voiceprints
        self.diarization = DiarizationEngine(expectedSpeakers: expectedSpeakers)
    }

    /// How many speakers the user said to expect, or `nil` when the clusterer was left to it.
    ///
    /// Kept so a finished run can tell one speaker it was *told* to find from one it collapsed
    /// to on its own. Only the second is worth putting in front of the user.
    private let expectedSpeakers: Int?

    /// Speech long enough that a single speaker is worth questioning.
    ///
    /// A judgement rather than a measurement. Below a few minutes a genuinely one-person
    /// recording is common enough that the note would be noise more often than help; above it,
    /// audio the app was asked to separate speakers in, coming back with exactly one, is far
    /// more often the collapse than a monologue.
    static let singleSpeakerNoticeFloor: TimeInterval = 180

    /// Records that diarization put everything on one speaker, when that is worth saying.
    ///
    /// Deliberately silent when `expectedSpeakers` was given: the user either asked for one
    /// speaker or asked for several and got them, and this has nothing to add to either.
    func noteIfCollapsedToOneSpeaker(_ spans: [DiarizedSpan]) {
        // A note already set is a diarization failure, which is the more specific explanation.
        guard speakerSeparationNote == nil, expectedSpeakers == nil else { return }
        guard Set(spans.map(\.speakerID)).count == 1 else { return }
        guard spans.reduce(0, { $0 + $1.range.duration }) >= Self.singleSpeakerNoticeFloor
        else { return }

        log.info("Diarization returned a single speaker across \(spans.count) span(s).")
        speakerSeparationNote = .collapsedToOneSpeaker
    }

    /// Diarizes a track, or returns no spans if the diarizer cannot.
    ///
    /// Losing speaker labels is a much smaller loss than losing the transcript. A track with
    /// no speech at all makes the diarizer throw `No speech detected in audio` — and an
    /// in-person meeting records exactly that on the system track, since nothing is playing
    /// through the Mac. Letting that error propagate used to discard the microphone
    /// transcript that had already succeeded.
    private func diarizeOrGiveUp(
        _ fileURL: URL,
        speakerIDPrefix: String,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async -> DiarizationEngine.DiarizationOutput {
        do {
            let output = try await diarization.diarizeWithEmbeddings(
                fileURL: fileURL, speakerIDPrefix: speakerIDPrefix, onProgress: onProgress)
            noteIfCollapsedToOneSpeaker(output.spans)
            return output
        } catch {
            log.warning(
                """
                Diarization failed for \(fileURL.lastPathComponent, privacy: .public): \
                \(error.localizedDescription, privacy: .public). \
                Continuing with a single speaker.
                """)
            // Kept rather than only logged. Continuing with one speaker is the right call, but
            // it yields a transcript identical in shape to a genuine one-person recording — and
            // a log line is not something the person reading that transcript will ever see.
            speakerSeparationNote = .failed(error.localizedDescription)
            return DiarizationEngine.DiarizationOutput(spans: [])
        }
    }

    /// Downloads the speech and diarization models if they are not cached.
    ///
    /// Call this before recording starts; both downloads are hundreds of megabytes on first
    /// run and would otherwise land on the user right when they stop a meeting.
    public func prepareModels(locale: Locale) async throws {
        try await transcriber.prepare(for: locale)
        try await diarization.prepareModels()
    }

    private func conditionAudioIfNeeded(_ fileURL: URL) -> (url: URL, cleanup: () -> Void) {
        guard preprocessesAudio else { return (fileURL, {}) }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_prep_\(UUID().uuidString).wav")
        do {
            try AudioPreprocessor.processFile(at: fileURL, outputURL: tempURL)
            return (tempURL, { try? FileManager.default.removeItem(at: tempURL) })
        } catch {
            log.warning("Audio preprocessing failed (\(error.localizedDescription)); using raw audio.")
            return (fileURL, {})
        }
    }

    private func maskEchoIfNeeded(
        _ fileURL: URL,
        analysis: EchoDetector.Analysis
    ) -> (url: URL, cleanup: () -> Void) {
        guard analysis.isEchoPresent else { return (fileURL, {}) }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_echo_\(UUID().uuidString).wav")
        do {
            let masked = try EchoDetector.maskPureEcho(
                microphoneURL: fileURL, analysis: analysis, outputURL: tempURL)
            if masked > 0 {
                return (tempURL, { try? FileManager.default.removeItem(at: tempURL) })
            }
            try? FileManager.default.removeItem(at: tempURL)
            return (fileURL, {})
        } catch {
            log.warning(
                "Echo masking failed (\(error.localizedDescription)); using raw microphone audio.")
            try? FileManager.default.removeItem(at: tempURL)
            return (fileURL, {})
        }
    }

    public func process(
        capture: CaptureResult,
        locale: Locale,
        localUserName: String = L10n.tr("나"),
        onProgress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> TranscriptAssembly.Output {
        // Cleared per run: a processor reused for a second recording must not report the first
        // one's failure.
        speakerSeparationNote = nil

        onProgress?(Progress(stage: .preparingModels, fraction: 0))
        try await prepareModels(locale: locale)

        // A track with nothing on it is skipped outright. An in-person meeting records a
        // silent system track, and Whisper spends about 1.4x the recording's length chewing
        // through silence to return nothing.
        let prompt = VocabularyPrompt.text(for: vocabulary.phrases)

        let audibleMicURL = capture.microphoneTrackURL.flatMap {
            AudioProbe.containsAudibleSound($0) ? $0 : nil
        }
        let audibleSystemURL = capture.systemTrackURL.flatMap {
            AudioProbe.containsAudibleSound($0) ? $0 : nil
        }

        // Analyze raw (un-normalized) tracks for speakerphone echo in online call mode.
        let echoAnalysis: EchoDetector.Analysis
        if suppressesEcho, !diarizesMicrophoneTrack,
            let micURL = audibleMicURL, let systemURL = audibleSystemURL
        {
            echoAnalysis = EchoDetector.analyze(microphoneURL: micURL, systemURL: systemURL)
            if echoAnalysis.isEchoPresent {
                log.info(
                    """
                    Speakerphone echo detected (lag=\(echoAnalysis.primaryLagMilliseconds)ms, \
                    leakGain=\(echoAnalysis.medianLeakGain, format: .fixed(precision: 2)), \
                    activeWindows=\(echoAnalysis.activeWindows)).
                    """)
            }
        } else {
            echoAnalysis = .none
        }

        var embeddingsBySpeakerID: [String: [Float]] = [:]

        var micSegments: [TranscriptSegment] = []
        if let micURL = audibleMicURL {
            let (echoMaskedURL, cleanupEcho) = maskEchoIfNeeded(micURL, analysis: echoAnalysis)
            defer { cleanupEcho() }

            // If pure-echo masking silenced the entire mic track (local user never spoke on
            // speakerphone), skip transcribing it outright.
            if AudioProbe.containsAudibleSound(echoMaskedURL) {
                let (audioURL, cleanup) = conditionAudioIfNeeded(echoMaskedURL)
                defer { cleanup() }

                onProgress?(Progress(stage: .transcribingMicrophone, fraction: 0.1))
                let transcribed = try await transcriber.transcribe(
                    fileURL: audioURL, locale: locale, prompt: prompt)
                let words = VocabularyCorrection.apply(transcribed, vocabulary: vocabulary)

                var spans: [DiarizedSpan] = []
                if diarizesMicrophoneTrack {
                    onProgress?(Progress(stage: .identifyingSpeakers, fraction: 0.3))
                    let diarized = await diarizeOrGiveUp(audioURL, speakerIDPrefix: "room")
                    spans = diarized.spans
                    embeddingsBySpeakerID.merge(diarized.embeddingsBySpeakerID) { _, new in new }
                }

                micSegments = TranscriptMerger.merge(
                    words: words, with: spans, track: .microphone,
                    fallbackSpeakerID: Speaker.localUserID)
            } else {
                log.info("Microphone track contained only speakerphone echo; skipping mic transcription.")
            }
        }

        var systemSegments: [TranscriptSegment] = []
        if let systemURL = audibleSystemURL {
            let (audioURL, cleanup) = conditionAudioIfNeeded(systemURL)
            defer { cleanup() }

            onProgress?(Progress(stage: .transcribingSystemAudio, fraction: 0.4))
            let transcribed = try await transcriber.transcribe(
                fileURL: audioURL, locale: locale, prompt: prompt)
            let words = VocabularyCorrection.apply(transcribed, vocabulary: vocabulary)

            onProgress?(Progress(stage: .identifyingSpeakers, fraction: 0.65))
            let diarized = await diarizeOrGiveUp(audioURL, speakerIDPrefix: "system") { fraction in
                onProgress?(
                    Progress(stage: .identifyingSpeakers, fraction: 0.65 + 0.3 * fraction))
            }
            embeddingsBySpeakerID.merge(diarized.embeddingsBySpeakerID) { _, new in new }

            systemSegments = TranscriptMerger.merge(
                words: words, with: diarized.spans, track: .system,
                fallbackSpeakerID: "system-1")
        }

        if echoAnalysis.isEchoPresent, !micSegments.isEmpty, !systemSegments.isEmpty {
            let before = micSegments.count
            micSegments = EchoSegmentFilter.filter(
                microphoneSegments: micSegments,
                systemSegments: systemSegments,
                analysis: echoAnalysis)
            let removed = before - micSegments.count
            if removed > 0 {
                log.info("Removed \(removed) residual speakerphone echo segment(s) from mic track.")
            }
        }

        var groups: [[TranscriptSegment]] = []
        if !micSegments.isEmpty { groups.append(micSegments) }
        if !systemSegments.isEmpty { groups.append(systemSegments) }

        onProgress?(Progress(stage: .assembling, fraction: 0.97))
        var output = TranscriptAssembly.combine(
            groups,
            localUserName: localUserName,
            embeddingsBySpeakerID: embeddingsBySpeakerID)
        // Skip automatic voiceprint naming if diarization collapsed a multi-speaker call into
        // one cluster, so a single person's name is never stamped onto everyone's lines.
        if speakerSeparationNote != .collapsedToOneSpeaker, !voiceprints.profiles.isEmpty {
            output.speakers = voiceprints.applyingMatches(to: output.speakers)
        }
        onProgress?(Progress(stage: .assembling, fraction: 1.0))

        log.info(
            "Processed meeting: \(output.segments.count) segment(s), \(output.speakers.count) speaker(s)."
        )
        return output
    }
}
