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

    /// Which speech recognizer produces this run's transcript.
    public let engine: TranscriptionEngine

    private let transcriber: any Transcribing
    private let diarization = DiarizationEngine()
    private let log = Logger(subsystem: "app.voicelog", category: "MeetingProcessor")

    public init(
        engine: TranscriptionEngine = .whisperLargeV3, diarizesMicrophoneTrack: Bool = false
    ) {
        self.engine = engine
        self.transcriber = engine.makeTranscriber()
        self.diarizesMicrophoneTrack = diarizesMicrophoneTrack
    }

    /// Downloads the speech and diarization models if they are not cached.
    ///
    /// Call this before recording starts; both downloads are hundreds of megabytes on first
    /// run and would otherwise land on the user right when they stop a meeting.
    public func prepareModels(locale: Locale) async throws {
        try await transcriber.prepare(for: locale)
        try await diarization.prepareModels()
    }

    public func process(
        capture: CaptureResult,
        locale: Locale,
        localUserName: String = "나",
        onProgress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> TranscriptAssembly.Output {
        onProgress?(Progress(stage: .preparingModels, fraction: 0))
        try await prepareModels(locale: locale)

        var groups: [[TranscriptSegment]] = []

        if let micURL = capture.microphoneTrackURL {
            onProgress?(Progress(stage: .transcribingMicrophone, fraction: 0.1))
            let words = try await transcriber.transcribe(fileURL: micURL, locale: locale)

            let spans: [DiarizedSpan]
            if diarizesMicrophoneTrack {
                onProgress?(Progress(stage: .identifyingSpeakers, fraction: 0.3))
                spans = try await diarization.diarize(fileURL: micURL, speakerIDPrefix: "room")
            } else {
                spans = []
            }

            groups.append(
                TranscriptMerger.merge(
                    words: words, with: spans, track: .microphone,
                    fallbackSpeakerID: Speaker.localUserID))
        }

        if let systemURL = capture.systemTrackURL {
            onProgress?(Progress(stage: .transcribingSystemAudio, fraction: 0.4))
            let words = try await transcriber.transcribe(fileURL: systemURL, locale: locale)

            onProgress?(Progress(stage: .identifyingSpeakers, fraction: 0.65))
            let spans = try await diarization.diarize(
                fileURL: systemURL, speakerIDPrefix: "system"
            ) { fraction in
                onProgress?(
                    Progress(stage: .identifyingSpeakers, fraction: 0.65 + 0.3 * fraction))
            }

            groups.append(
                TranscriptMerger.merge(
                    words: words, with: spans, track: .system,
                    fallbackSpeakerID: "system-1"))
        }

        onProgress?(Progress(stage: .assembling, fraction: 0.97))
        let output = TranscriptAssembly.combine(groups, localUserName: localUserName)
        onProgress?(Progress(stage: .assembling, fraction: 1.0))

        log.info(
            "Processed meeting: \(output.segments.count) segment(s), \(output.speakers.count) speaker(s)."
        )
        return output
    }
}
