import Foundation

/// A saved model answer, kept alongside the recording that produced it.
///
/// A summary that disappears when the window closes is barely worth generating — and
/// regenerating it costs another request, another wait, and on a paid provider another bill.
public struct IntelligenceNote: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    /// Which prompt produced it, so a list of notes is readable without opening each one.
    public var promptTitle: String
    public var text: String
    /// Recorded because answers are not reproducible across models, and knowing which one
    /// wrote a summary is the first thing you want when it looks wrong.
    public var model: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        promptTitle: String,
        text: String,
        model: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.promptTitle = promptTitle
        self.text = text
        self.model = model
        self.createdAt = createdAt
    }
}

/// What the caller sees while a request runs.
public enum IntelligenceEvent: Sendable, Equatable {
    /// Human-readable progress, for meetings long enough to need more than one request.
    case status(String)
    /// A piece of the answer.
    case text(String)
}

/// Runs a prompt against a recording, splitting the work when the meeting is too long to send
/// in one request.
public struct IntelligenceService: Sendable {

    private let client: LLMClient

    public init(client: LLMClient = LLMClient()) {
        self.client = client
    }

    /// Streams the model's answer.
    ///
    /// Short meetings go straight to the model. Long ones are condensed chunk by chunk first
    /// and the condensations are then answered over — the alternative, silently truncating the
    /// transcript, would produce a confident summary of half a meeting with no sign that
    /// anything was missing.
    public func run(
        prompt: IntelligencePrompt,
        on recording: Recording,
        question: String = "",
        notes: String = "",
        configuration: LLMConfiguration,
        apiKey: String?,
        chunkLimit: Int? = nil
    ) -> AsyncThrowingStream<IntelligenceEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let effectiveChunkLimit =
                        chunkLimit ?? configuration.provider.recommendedChunkLimit
                    let chunks = TranscriptPrompt.chunks(recording, limit: effectiveChunkLimit)
                    guard !chunks.isEmpty else { throw LLMError.emptyResponse }

                    var header = TranscriptPrompt.header(for: recording)
                    if let bookmarkBlock = TranscriptPrompt.bookmarksSection(for: recording) {
                        header += "\n\n\(bookmarkBlock)"
                    }
                    let transcript: String

                    if chunks.count == 1 {
                        transcript = "\(header)\n\n\(chunks[0])"
                    } else {
                        var digests: [String] = []
                        let focusHint = notes.isEmpty ? question : notes
                        for (index, chunk) in chunks.enumerated() {
                            try Task.checkCancellation()
                            continuation.yield(
                                .status(
                                    L10n.tr(
                                        "긴 회의를 나눠 읽는 중… (%d/%d)",
                                        index + 1, chunks.count)))
                            let digest = try await client.complete(
                                system: prompt.system,
                                user: Self.condensePrompt(
                                    chunk: chunk, index: index, total: chunks.count,
                                    question: focusHint),
                                configuration: configuration,
                                apiKey: apiKey)
                            digests.append(
                                L10n.tr("── 구간 %d/%d ──", index + 1, chunks.count) + "\n\(digest)")
                        }
                        continuation.yield(.status(L10n.tr("정리한 내용을 종합하는 중…")))
                        transcript = "\(header)\n\n" + digests.joined(separator: "\n\n")
                    }

                    try Task.checkCancellation()
                    let user = prompt.filled(
                        transcript: transcript, question: question, notes: notes)
                    for try await piece in client.stream(
                        system: prompt.system, user: user,
                        configuration: configuration, apiKey: apiKey)
                    {
                        continuation.yield(.text(piece))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Translation

    /// Translates every segment into `languageIdentifier`, batch by batch.
    ///
    /// Batches run one after another rather than concurrently. Firing twenty requests at once
    /// would be faster against a cloud provider and would flatten a local model — and the local
    /// case is the default here. Sequential also means a rate limit stops the run at a known
    /// point instead of scattering failures across the transcript.
    ///
    /// Returns a translation covering whatever succeeded. A batch whose reply cannot be matched
    /// back to its segments is skipped, not guessed at: those segments keep their original text
    /// and `coverage` reports the shortfall.
    public func translate(
        _ recording: Recording,
        to languageIdentifier: String,
        configuration: LLMConfiguration,
        apiKey: String?,
        batchLimit: Int? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> TranslatedTranscript {
        let effectiveBatchLimit =
            batchLimit ?? configuration.provider.recommendedTranslationBatchLimit
        let batches = TranscriptTranslator.batches(
            recording.segments, limit: effectiveBatchLimit)
        guard !batches.isEmpty else { throw LLMError.emptyResponse }

        let system = TranscriptTranslator.systemPrompt(targetLanguage: languageIdentifier)
        var texts: [String: String] = [:]

        for (index, batch) in batches.enumerated() {
            try Task.checkCancellation()
            onProgress?(index + 1, batches.count)

            let reply = try await client.complete(
                system: system,
                user: TranscriptTranslator.userPrompt(for: batch),
                configuration: configuration,
                apiKey: apiKey)

            texts.merge(TranscriptTranslator.parse(reply, for: batch)) { _, new in new }
        }

        guard !texts.isEmpty else { throw LLMError.emptyResponse }
        return TranslatedTranscript(
            languageIdentifier: languageIdentifier, texts: texts, model: configuration.model)
    }

    // MARK: - Cross-Meeting Q&A & Raw Prompt Streaming

    /// Streams an answer for arbitrary system + user prompts (used by Live Copilot).
    public func streamPrompt(
        system: String,
        user: String,
        configuration: LLMConfiguration,
        apiKey: String?
    ) -> AsyncThrowingStream<String, Error> {
        client.stream(
            system: system,
            user: user,
            configuration: configuration,
            apiKey: apiKey)
    }

    /// Streams an answer to `question` across multiple meetings packed by ``CrossMeetingContext``.
    public func askAcrossMeetings(
        question: String,
        context: String,
        configuration: LLMConfiguration,
        apiKey: String?
    ) -> AsyncThrowingStream<String, Error> {
        client.stream(
            system: CrossMeetingContext.systemPrompt,
            user: CrossMeetingContext.userPrompt(context: context, question: question),
            configuration: configuration,
            apiKey: apiKey)
    }

    /// The map step of the long-meeting path.
    ///
    /// The instruction insists on keeping speaker names and timecodes: without them the final
    /// pass could still write a fluent summary, but it could no longer say who committed to
    /// what — which for a meeting transcript is most of the value.
    static func condensePrompt(chunk: String, index: Int, total: Int, question: String) -> String {
        var instruction = L10n.tr("prompt.condense.instruction", index + 1, total)
        if !question.isEmpty {
            instruction += "\n" + L10n.tr("prompt.condense.questionSuffix", question)
        }
        return """
            \(instruction)

            <chunk>
            \(chunk)
            </chunk>
            """
    }
}
