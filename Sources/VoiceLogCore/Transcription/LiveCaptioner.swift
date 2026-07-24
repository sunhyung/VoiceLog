import AVFoundation
import Foundation
import OSLog
import Speech

/// Captions a recording as it happens.
///
/// Feeds microphone buffers to `SpeechAnalyzer` and publishes what it hears, so the user can
/// watch the meeting being transcribed instead of finding out afterwards that the language was
/// wrong or the microphone was muted.
///
/// Deliberately separate from the recording itself. Captions are a live convenience; the saved
/// transcript is the record, produced from the file afterwards by whichever engine the user
/// chose. So failures here are logged and swallowed rather than allowed to interrupt a
/// recording in progress — a caption that drops words costs a moment's confusion, while losing
/// the audio cannot be undone.
public actor LiveCaptioner {

    private let log = Logger(subsystem: "app.voicelog", category: "LiveCaptioner")

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var collector: Task<Void, Never>?

    /// The caption so far.
    public private(set) var buffer = LiveCaptionBuffer()

    /// Called on every change, so the UI does not have to poll.
    private var onUpdate: (@Sendable (LiveCaptionBuffer) -> Void)?

    public init() {}

    /// Whether live captioning can run at all for `locale`.
    ///
    /// Checked up front so the UI can decline to offer captions rather than starting a
    /// recording and showing an empty caption bar that never fills.
    public static func isAvailable(for locale: Locale) async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        let supported = await SpeechTranscriber.supportedLocales
        return supported.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }

    // MARK: - Lifecycle

    /// Starts captioning. Returns `false` when captions are unavailable for this language,
    /// which is not an error — the recording simply proceeds without them.
    @discardableResult
    public func start(
        locale: Locale, onUpdate: @escaping @Sendable (LiveCaptionBuffer) -> Void
    ) async -> Bool {
        await stop()

        guard await Self.isAvailable(for: locale) else {
            log.info("Live captions unavailable for \(locale.identifier); recording without them")
            return false
        }

        // `.volatileResults` is what makes this live rather than a delayed transcript: without
        // it the recognizer reports only once a phrase has settled, and the caption lurches
        // forward a sentence at a time, seconds after it was spoken.
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: [])

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()

        self.transcriber = transcriber
        self.analyzer = analyzer
        self.inputContinuation = continuation
        self.onUpdate = onUpdate
        buffer.reset()

        // Collection has to be in flight before audio starts arriving, or the first results are
        // produced with nobody listening.
        collector = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    await self?.accept(String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {
                await self?.noteCollectionFailure(error)
            }
        }

        do {
            try await analyzer.start(inputSequence: stream)
            return true
        } catch {
            log.error("Live captions failed to start: \(error.localizedDescription)")
            await stop()
            return false
        }
    }

    /// Hands one buffer of microphone audio to the recognizer.
    ///
    /// Ignored when captioning is not running, so the capture path can call this
    /// unconditionally rather than branching on caption state for every buffer.
    public func append(_ audio: CapturedAudio) {
        inputContinuation?.yield(AnalyzerInput(buffer: audio.buffer))
    }

    /// Stops captioning and releases the recognizer.
    public func stop() async {
        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer {
            // The recording is over and the saved transcript comes from the file, so there is
            // nothing to gain by waiting for the last partial result to settle.
            await analyzer.cancelAndFinishNow()
        }
        analyzer = nil
        transcriber = nil

        collector?.cancel()
        collector = nil
        onUpdate = nil
    }

    /// Clears the caption without tearing the recognizer down.
    public func clear() {
        buffer.reset()
        onUpdate?(buffer)
    }

    // MARK: - Results

    private func accept(_ text: String, isFinal: Bool) {
        buffer.accept(text, isFinal: isFinal)
        onUpdate?(buffer)
    }

    private func noteCollectionFailure(_ error: Error) {
        // Captions stopping mid-recording must not stop the recording: the audio is the part
        // that cannot be recreated, and the transcript is produced from the file afterwards.
        log.error("Live caption stream ended early: \(error.localizedDescription)")
    }
}
