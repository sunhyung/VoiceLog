import Foundation
import Testing

@testable import VoiceLogCore

private func noteFixture(
    speakerName: String = "김철수",
    texts: [String] = ["배포 일정을 확인했습니다", "다음 주 화요일에 릴리스합니다"]
) -> Recording {
    Recording(
        title: "주간 회의",
        createdAt: Date(timeIntervalSince1970: 1_770_000_000),
        duration: 125,
        localeIdentifier: "ko-KR",
        speakers: [
            Speaker(id: "mic-1", displayName: speakerName, track: .microphone, colorIndex: 0)
        ],
        segments: texts.enumerated().map { index, text in
            TranscriptSegment(
                track: .microphone, speakerID: "mic-1",
                range: TimeRange(start: Double(index) * 65, end: Double(index) * 65 + 60),
                text: text, isFinal: true)
        })
}

// MARK: - Provider configuration

@Suite("LLMConfiguration")
struct LLMConfigurationTests {

    @Test("the local providers are the ones that need no key and no network")
    func localProvidersNeedNoKey() {
        #expect(LLMProvider.ollama.isLocal)
        #expect(LLMProvider.lmStudio.isLocal)
        #expect(!LLMProvider.ollama.requiresAPIKey)
        #expect(!LLMProvider.anthropic.isLocal)
        #expect(LLMProvider.anthropic.requiresAPIKey)
    }

    @Test("only Anthropic uses the Messages API shape")
    func wireFormats() {
        #expect(LLMProvider.anthropic.wireFormat == .anthropicMessages)
        #expect(LLMProvider.claudeCode.wireFormat == .commandLine)
        #expect(LLMProvider.appleIntelligence.wireFormat == .appleFoundationModels)
        for provider in LLMProvider.allCases
        where provider != .anthropic && !provider.usesHeadlessCLI && !provider.usesAppleIntelligence
        {
            #expect(provider.wireFormat == .openAIChatCompletions)
        }
    }

    @Test("each format maps to its own endpoint path")
    func endpointPaths() {
        let anthropic = LLMConfiguration(provider: .anthropic)
        #expect(anthropic.endpointURL?.absoluteString == "https://api.anthropic.com/v1/messages")

        let ollama = LLMConfiguration(provider: .ollama)
        #expect(ollama.endpointURL?.absoluteString == "http://localhost:11434/v1/chat/completions")
    }

    @Test("a trailing slash on the base URL does not produce a doubled path separator")
    func trailingSlashTrimmed() {
        let config = LLMConfiguration(provider: .custom, baseURLOverride: "http://box.local:8080/")

        #expect(config.baseURL == "http://box.local:8080")
        #expect(config.endpointURL?.absoluteString == "http://box.local:8080/v1/chat/completions")
    }

    @Test("an override replaces the provider default, and clearing it restores the default")
    func overrideTakesPrecedence() {
        var config = LLMConfiguration(provider: .ollama, baseURLOverride: "http://nas:11434")
        #expect(config.baseURL == "http://nas:11434")

        config.baseURLOverride = "   "
        #expect(config.baseURL == "http://localhost:11434")
    }

    @Test("a cloud provider is unusable without a key, a local one is usable without")
    func usability() {
        #expect(!LLMConfiguration(provider: .anthropic).isUsable(hasAPIKey: false))
        #expect(LLMConfiguration(provider: .anthropic).isUsable(hasAPIKey: true))
        #expect(LLMConfiguration(provider: .ollama).isUsable(hasAPIKey: false))
    }

    @Test("a blank model makes the configuration unusable")
    func blankModelIsUnusable() {
        var config = LLMConfiguration(provider: .ollama)
        config.model = "  "

        #expect(!config.isUsable(hasAPIKey: false))
    }

    @Test("an empty custom base URL has no endpoint")
    func customWithoutBaseURL() {
        let config = LLMConfiguration(provider: .custom, model: "whatever")

        #expect(config.endpointURL == nil)
        #expect(!config.isUsable(hasAPIKey: true))
    }

    @Test("settings written before a field existed still decode")
    func lenientDecoding() throws {
        // Exactly what an older build would have written: no `adaptiveThinking` key.
        let json = #"{"provider":"anthropic","baseURLOverride":"","model":"claude-opus-4-8"}"#
        let config = try JSONDecoder().decode(LLMConfiguration.self, from: Data(json.utf8))

        #expect(config.provider == .anthropic)
        #expect(config.model == "claude-opus-4-8")
        #expect(config.maxOutputTokens == 8192)
        #expect(config.adaptiveThinking)
    }

    @Test("a stored blank model falls back to the provider default rather than staying unusable")
    func decodingBlankModelFallsBack() throws {
        let json = #"{"provider":"ollama","model":""}"#
        let config = try JSONDecoder().decode(LLMConfiguration.self, from: Data(json.utf8))

        #expect(config.model == LLMProvider.ollama.defaultModel)
    }

    @Test("settings written before the CLI command existed still decode")
    func lenientDecodingCLICommand() throws {
        let json = #"{"provider":"claudeCode","model":""}"#
        let config = try JSONDecoder().decode(LLMConfiguration.self, from: Data(json.utf8))

        #expect(config.provider == .claudeCode)
        #expect(config.cliCommand == "claude")
    }

    @Test("the CLI needs no key and no URL, only a command")
    func cliUsability() {
        #expect(!LLMProvider.claudeCode.requiresAPIKey)
        #expect(!LLMProvider.claudeCode.isLocal)

        let config = LLMConfiguration(provider: .claudeCode)
        #expect(config.endpointURL == nil)
        #expect(config.isUsable(hasAPIKey: false))

        var blank = config
        blank.cliCommand = "  "
        #expect(!blank.isUsable(hasAPIKey: false))
    }
}

// MARK: - Headless CLI

@Suite("HeadlessCLIRunner")
struct HeadlessCLIRunnerTests {

    @Test("arguments print as text with tools off and the prompt on stdin, not argv")
    func argumentsShape() {
        let args = HeadlessCLIRunner.arguments(system: "s", user: "long…", model: "opus")

        #expect(args.contains("-p"))
        #expect(args.contains("--output-format"))
        #expect(args.contains("text"))
        // Tools off: the model reads prose, it must not act on it.
        #expect(args.contains("--tools"))
        // The transcript itself rides stdin — argv has a ceiling, a pipe does not.
        #expect(!args.contains("long…"))
        #expect(args.contains("--system-prompt"))
        #expect(args.contains("--model"))
    }

    @Test("a blank model omits the flag so the CLI uses its own default")
    func blankModelOmitsFlag() {
        let args = HeadlessCLIRunner.arguments(system: "s", user: "u", model: "  ")

        #expect(!args.contains("--model"))
    }

    @Test("unresolvable commands resolve to nil without spawning anything")
    func resolveFailures() {
        let runner = HeadlessCLIRunner()

        #expect(runner.resolve("") == nil)
        #expect(runner.resolve("   ") == nil)
        #expect(runner.resolve("/nonexistent/voice-log-test-binary") == nil)
    }

    @Test("an absolute executable path is used as-is when it runs")
    func resolveAbsolutePath() {
        #expect(HeadlessCLIRunner().resolve("/bin/zsh") == "/bin/zsh")
    }
}

// MARK: - Request construction

@Suite("LLMClient.makeRequest")
struct LLMRequestTests {

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("an Anthropic request carries the key and version headers the API requires")
    func anthropicHeaders() throws {
        let request = try LLMClient().makeRequest(
            system: "s", user: "u",
            configuration: LLMConfiguration(provider: .anthropic),
            apiKey: "sk-test")

        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpMethod == "POST")
    }

    @Test("an OpenAI-compatible request uses a bearer token instead")
    func openAIHeaders() throws {
        let request = try LLMClient().makeRequest(
            system: "s", user: "u",
            configuration: LLMConfiguration(provider: .groq),
            apiKey: "gsk-test")

        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer gsk-test")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
    }

    @Test("a local provider sends no authorization header at all")
    func localSendsNoAuth() throws {
        let request = try LLMClient().makeRequest(
            system: "s", user: "u",
            configuration: LLMConfiguration(provider: .ollama),
            apiKey: nil)

        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("a missing key for a cloud provider is reported as such, not as a generic failure")
    func missingKeyIsNamed() {
        #expect(throws: LLMError.missingAPIKey(LLMProvider.openAI.displayName)) {
            try LLMClient().makeRequest(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .openAI),
                apiKey: "   ")
        }
    }

    @Test("the Anthropic body puts the system prompt in its own field, not in the messages")
    func anthropicBodyShape() throws {
        let request = try LLMClient().makeRequest(
            system: "규칙", user: "질문",
            configuration: LLMConfiguration(provider: .anthropic, maxOutputTokens: 4096),
            apiKey: "sk-test")
        let json = try body(request)

        #expect(json["system"] as? String == "규칙")
        #expect(json["model"] as? String == "claude-opus-4-8")
        #expect(json["max_tokens"] as? Int == 4096)
        #expect(json["stream"] as? Bool == true)

        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "질문")
    }

    @Test("adaptive thinking is requested by default and omitted when turned off")
    func thinkingIsOptional() throws {
        let on = try body(
            LLMClient().makeRequest(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .anthropic),
                apiKey: "sk-test"))
        let thinking = try #require(on["thinking"] as? [String: Any])
        #expect(thinking["type"] as? String == "adaptive")
        // A fixed token budget is rejected on current models; it must never be sent.
        #expect(thinking["budget_tokens"] == nil)

        let off = try body(
            LLMClient().makeRequest(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .anthropic, adaptiveThinking: false),
                apiKey: "sk-test"))
        #expect(off["thinking"] == nil)
    }

    @Test("thinking is never sent to a provider that would not understand it")
    func noThinkingOnOpenAIShape() throws {
        let json = try body(
            LLMClient().makeRequest(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .ollama),
                apiKey: nil))

        #expect(json["thinking"] == nil)
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[1]["role"] as? String == "user")
    }

    @Test("streaming can be turned off for callers that want one whole response")
    func nonStreamingOmitsTheFlag() throws {
        let json = try body(
            LLMClient().makeRequest(
                system: "s", user: "u",
                configuration: LLMConfiguration(provider: .ollama),
                apiKey: nil, stream: false))

        #expect(json["stream"] == nil)
    }
}

// MARK: - Streaming

@Suite("SSEParser")
struct SSEParserTests {

    @Test("an Anthropic text delta yields its text")
    func anthropicDelta() {
        let line =
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"안녕"}}"#

        #expect(SSEParser.text(from: line, format: .anthropicMessages) == "안녕")
    }

    @Test("events that carry no answer are skipped rather than yielded as empty text")
    func anthropicNonTextEventsIgnored() {
        let lines = [
            #"data: {"type":"ping"}"#,
            #"data: {"type":"message_start","message":{"id":"msg_1"}}"#,
            #"data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":""}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            "event: content_block_delta",
            "",
        ]

        for line in lines {
            #expect(SSEParser.text(from: line, format: .anthropicMessages) == nil)
        }
    }

    @Test("an OpenAI-shaped delta yields its content")
    func openAIDelta() {
        let line = #"data: {"choices":[{"delta":{"content":"hello"},"index":0}]}"#

        #expect(SSEParser.text(from: line, format: .openAIChatCompletions) == "hello")
    }

    @Test("the OpenAI role announcement and terminator produce nothing")
    func openAINonTextEventsIgnored() {
        #expect(
            SSEParser.text(
                from: #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#,
                format: .openAIChatCompletions) == nil)
        #expect(SSEParser.text(from: "data: [DONE]", format: .openAIChatCompletions) == nil)
    }

    @Test("a malformed line is skipped instead of ending the stream")
    func malformedLineIgnored() {
        #expect(SSEParser.text(from: "data: {not json", format: .anthropicMessages) == nil)
        #expect(SSEParser.text(from: "data: {not json", format: .openAIChatCompletions) == nil)
    }
}

// MARK: - Prompts

@Suite("IntelligencePrompt")
struct PromptTests {

    @Test("the transcript and question placeholders are both filled")
    func fillsPlaceholders() {
        let prompt = IntelligencePrompt(
            title: "t", system: "s", template: "Q: {{question}}\nT: {{transcript}}")

        #expect(prompt.filled(transcript: "대화", question: "언제?") == "Q: 언제?\nT: 대화")
    }

    @Test("a template that forgot the placeholder still gets the transcript")
    func missingPlaceholderAppends() {
        let prompt = IntelligencePrompt(title: "t", system: "s", template: "요약하세요.")
        let filled = prompt.filled(transcript: "대화 내용")

        #expect(filled.hasPrefix("요약하세요."))
        #expect(filled.contains("대화 내용"))
    }

    @Test("every built-in prompt references the transcript")
    func builtInsUseTheTranscript() {
        for prompt in PromptLibrary.builtIns {
            #expect(prompt.template.contains("{{transcript}}"))
            #expect(!prompt.title.isEmpty)
            #expect(prompt.isBuiltIn)
        }
    }

    @Test("built-in identifiers are stable and distinct, so saved choices survive a relaunch")
    func builtInIDsAreUnique() {
        let ids = PromptLibrary.builtIns.map(\.id)

        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(PromptLibrary.chat.id))
    }

    @Test("custom prompts follow the built-ins and cannot shadow one")
    func customPromptsCannotShadowBuiltIns() {
        let impostor = IntelligencePrompt(
            id: PromptLibrary.builtIns[0].id, title: "가짜", system: "", template: "{{transcript}}")
        let mine = IntelligencePrompt(title: "내 프롬프트", system: "", template: "{{transcript}}")

        let all = PromptLibrary.all(customPrompts: [impostor, mine])

        #expect(all.count == PromptLibrary.builtIns.count + 1)
        #expect(all.last?.title == "내 프롬프트")
        #expect(!all.contains { $0.title == "가짜" })
    }
}

// MARK: - Transcript rendering

@Suite("TranscriptPrompt")
struct TranscriptPromptTests {

    @Test("each line carries a timecode and the speaker's name")
    func renderShape() {
        let rendered = TranscriptPrompt.render(noteFixture())

        #expect(rendered.contains("[00:00] 김철수: 배포 일정을 확인했습니다"))
        #expect(rendered.contains("[01:05] 김철수: 다음 주 화요일에 릴리스합니다"))
    }

    @Test("a short meeting is a single chunk")
    func shortMeetingIsOneChunk() {
        #expect(TranscriptPrompt.chunks(noteFixture()).count == 1)
    }

    @Test("a transcript with no segments produces no chunks at all")
    func emptyTranscriptProducesNoChunks() {
        let empty = Recording(title: "빈 녹음", localeIdentifier: "ko-KR")

        #expect(TranscriptPrompt.chunks(empty).isEmpty)
    }

    @Test("a long meeting is split, and every line survives the split")
    func longMeetingIsSplitLosslessly() {
        let recording = noteFixture(texts: (1...40).map { "\($0)번째 발언입니다" })
        let chunks = TranscriptPrompt.chunks(recording, limit: 120)

        #expect(chunks.count > 1)
        let lineCount = chunks.reduce(0) { $0 + $1.split(separator: "\n").count }
        #expect(lineCount == recording.segments.count)
        for chunk in chunks {
            #expect(!chunk.isEmpty)
        }
    }

    @Test("no chunk exceeds the limit when the lines themselves fit")
    func chunksRespectTheLimit() {
        let recording = noteFixture(texts: (1...40).map { "\($0)번째 발언입니다" })

        for chunk in TranscriptPrompt.chunks(recording, limit: 200) {
            #expect(chunk.count <= 200)
        }
    }

    @Test("a single line longer than the limit is kept whole rather than cut mid-sentence")
    func oversizedSegmentIsNotSplit() {
        let long = String(repeating: "가", count: 500)
        let chunks = TranscriptPrompt.chunks(noteFixture(texts: [long]), limit: 50)

        #expect(chunks.count == 1)
        #expect(chunks[0].contains(long))
    }

    @Test("the header gives the model the title, date and speakers")
    func headerContext() {
        let header = TranscriptPrompt.header(for: noteFixture())

        #expect(header.contains("주간 회의"))
        #expect(header.contains("김철수"))
        #expect(header.contains("02:05"))
    }
}

// MARK: - Long-meeting condensation

@Suite("IntelligenceService.condensePrompt")
struct CondenseTests {

    @Test("the condense step is told to keep attribution, not to summarise")
    func keepsAttribution() {
        let prompt = IntelligenceService.condensePrompt(
            chunk: "[00:00] 김철수: 안녕", index: 0, total: 3, question: "")

        #expect(prompt.contains("1번째 구간"))
        #expect(prompt.contains("전체 3개"))
        #expect(prompt.contains("타임코드"))
        #expect(prompt.contains("[00:00] 김철수: 안녕"))
    }

    @Test("a chat question is carried into each chunk so the answer is not lost in condensation")
    func questionSurvivesCondensation() {
        let withQuestion = IntelligenceService.condensePrompt(
            chunk: "c", index: 0, total: 2, question: "예산은 얼마인가요?")
        let without = IntelligenceService.condensePrompt(
            chunk: "c", index: 0, total: 2, question: "")

        #expect(withQuestion.contains("예산은 얼마인가요?"))
        #expect(!without.contains("질문"))
    }
}

// MARK: - Saved notes

@Suite("Recording notes")
struct RecordingNoteTests {

    private func note(_ title: String) -> IntelligenceNote {
        IntelligenceNote(promptTitle: title, text: "\(title) 내용", model: "claude-opus-4-8")
    }

    @Test("a recording starts with no notes")
    func startsEmpty() {
        #expect(noteFixture().notes == nil)
    }

    @Test("notes accumulate newest first instead of replacing each other")
    func notesAccumulate() {
        let recording = noteFixture()
            .addingNote(note("회의 요약"))
            .addingNote(note("액션 아이템"))

        #expect(recording.notes?.count == 2)
        #expect(recording.notes?.first?.promptTitle == "액션 아이템")
        #expect(recording.notes?.last?.promptTitle == "회의 요약")
    }

    @Test("adding a note changes nothing else about the recording")
    func addingLeavesTranscriptAlone() {
        let original = noteFixture()
        let updated = original.addingNote(note("회의 요약"))

        #expect(updated.segments == original.segments)
        #expect(updated.speakers == original.speakers)
        #expect(updated.title == original.title)
    }

    @Test("a note can be removed, and removing an unknown one is a no-op")
    func removingNotes() {
        let kept = note("회의 요약")
        let dropped = note("액션 아이템")
        let recording = noteFixture().addingNote(kept).addingNote(dropped)

        let after = recording.removingNote(withID: dropped.id)
        #expect(after.notes?.map(\.id) == [kept.id])

        #expect(after.removingNote(withID: UUID()) == after)
        #expect(noteFixture().removingNote(withID: UUID()).notes == nil)
    }

    @Test("a recording saved before notes existed still decodes")
    func decodesWithoutNotesKey() throws {
        var original = noteFixture()
        original.notes = nil
        let data = try JSONEncoder().encode(original)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // An absent key, not a null one — this is the shape older files actually have.
        #expect(json["notes"] == nil)
        #expect(try JSONDecoder().decode(Recording.self, from: data) == original)
    }
}
