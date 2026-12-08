import Foundation
import Observation
import OSLog
import VoiceLogCore

/// Owns everything about talking to a language model: which provider, which prompts, and the
/// answer currently streaming in.
///
/// Kept apart from `RecorderViewModel` because the two have nothing to do with each other —
/// recording works with no provider configured, and summarising works on a recording made
/// weeks ago. Bundling them would mean every AI setting change invalidated the recorder view.
@MainActor
@Observable
final class IntelligenceViewModel {

    // MARK: - Settings

    var configuration: LLMConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            if configuration.provider != oldValue.provider {
                // Each provider has its own key, its own host and its own model names; carrying
                // any of them across would produce a request that fails for a reason the user
                // cannot see. Reset to that provider's defaults instead.
                configuration.baseURLOverride = ""
                configuration.model = configuration.provider.defaultModel
                refreshKeyPresence()
            }
            persistConfiguration()
        }
    }

    var customPrompts: [IntelligencePrompt] {
        didSet { persistCustomPrompts() }
    }

    /// Automatically generates a short descriptive meeting title once a live recording finishes
    /// transcribing (opt-in so transcripts are never sent to an LLM unexpectedly).
    var autoGenerateTitle: Bool = false {
        didSet {
            guard autoGenerateTitle != oldValue else { return }
            UserDefaults.standard.set(autoGenerateTitle, forKey: Self.autoTitleKey)
        }
    }

    /// Automatically runs the chosen summary prompt once transcription finishes.
    var autoSummarize: Bool = false {
        didSet {
            guard autoSummarize != oldValue else { return }
            UserDefaults.standard.set(autoSummarize, forKey: Self.autoSummarizeKey)
        }
    }

    /// Which prompt `autoSummarize` runs (defaults to built-in "회의 요약").
    var autoSummaryPromptID: UUID = PromptLibrary.builtIns[0].id {
        didSet {
            guard autoSummaryPromptID != oldValue else { return }
            UserDefaults.standard.set(
                autoSummaryPromptID.uuidString, forKey: Self.autoSummaryPromptKey)
        }
    }

    /// Whether a key for the current provider is in the Keychain.
    ///
    /// The key itself is never read back into the UI. There is no reason for it to sit in an
    /// observable object, and a field that shows a stored secret invites shoulder-surfing.
    private(set) var hasAPIKey = false

    /// Current readiness of macOS's built-in Apple Intelligence model.
    private(set) var appleIntelligenceStatus: AppleIntelligenceStatus =
        AppleIntelligenceRunner.availabilityStatus

    var prompts: [IntelligencePrompt] { PromptLibrary.all(customPrompts: customPrompts) }

    /// True when a request would actually be sent rather than failing on missing settings.
    var isReady: Bool {
        if configuration.provider.usesAppleIntelligence {
            return appleIntelligenceStatus.isAvailable
        }
        return configuration.isUsable(hasAPIKey: hasAPIKey)
    }

    private var notReadyErrorMessage: String {
        if configuration.provider.usesAppleIntelligence {
            return appleIntelligenceStatus.localizedDescription
        }
        return configuration.provider.requiresAPIKey && !hasAPIKey
            ? LLMError.missingAPIKey(configuration.provider.displayName).localizedDescription
            : LLMError.notConfigured.localizedDescription
    }

    /// Warning to show before anything is sent off this machine.
    var privacyWarning: String? {
        if configuration.provider.isLocal {
            return nil
        }
        if configuration.provider.usesHeadlessCLI {
            return L10n.tr("전사 내용 전체가 claude CLI를 통해 Anthropic으로 전송됩니다.")
        }
        return L10n.tr("전사 내용 전체가 %@ 서버로 전송됩니다.", configuration.provider.displayName)
    }

    // MARK: - Run state

    private(set) var isRunning = false
    /// Which recording the current or most recent run belongs to, so navigating to another
    /// recording does not display a different meeting's streamed answer.
    private(set) var activeRecordingID: Recording.ID?
    /// Progress text for long meetings, which take more than one request.
    private(set) var status = ""
    /// The answer so far. Shown as it arrives so a slow local model does not look hung.
    private(set) var streamedText = ""
    private(set) var runningPromptTitle = ""
    var errorMessage: String?

    // MARK: - Cross-Meeting Q&A State

    private(set) var isAskingAcrossMeetings = false
    private(set) var crossMeetingQuestion = ""
    private(set) var crossMeetingAnswer = ""
    private(set) var crossMeetingSources: [Recording] = []
    var crossMeetingError: String?

    // MARK: - Live Mid-Meeting Copilot State

    private(set) var isRunningLiveCopilot = false
    private(set) var liveCopilotTitle = ""
    private(set) var liveCopilotAnswer = ""
    var liveCopilotError: String?

    // MARK: - Weekly Report State

    private(set) var isGeneratingWeeklyReport = false
    private(set) var weeklyReportText = ""
    var weeklyReportError: String?

    // MARK: - Collaborators

    private let service = IntelligenceService()
    private let log = Logger(subsystem: "app.voicelog", category: "Intelligence")
    private var runTask: Task<Void, Never>?
    private var crossMeetingTask: Task<Void, Never>?
    private var liveCopilotTask: Task<Void, Never>?
    private var weeklyReportTask: Task<Void, Never>?

    private static let configurationKey = "VoiceLog.llmConfiguration"
    private static let promptsKey = "VoiceLog.customPrompts"
    private static let autoTitleKey = "VoiceLog.autoGenerateTitle"
    private static let autoSummarizeKey = "VoiceLog.autoSummarize"
    private static let autoSummaryPromptKey = "VoiceLog.autoSummaryPromptID"

    init() {
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()

        if let data = defaults.data(forKey: Self.configurationKey),
            let saved = try? decoder.decode(LLMConfiguration.self, from: data)
        {
            configuration = saved
        } else if AppleIntelligenceRunner.isAvailable {
            // Zero-config on-device default on Macs where Apple Intelligence is ready.
            configuration = LLMConfiguration(provider: .appleIntelligence)
        } else {
            // Local by default. Everything else this app does stays on the Mac; the AI features
            // should not be the one place that quietly starts uploading meeting transcripts.
            configuration = LLMConfiguration(provider: .ollama)
        }

        if let data = defaults.data(forKey: Self.promptsKey),
            let saved = try? decoder.decode([IntelligencePrompt].self, from: data)
        {
            customPrompts = saved
        } else {
            customPrompts = []
        }

        autoGenerateTitle = defaults.bool(forKey: Self.autoTitleKey)
        autoSummarize = defaults.bool(forKey: Self.autoSummarizeKey)
        if let rawID = defaults.string(forKey: Self.autoSummaryPromptKey),
            let parsed = UUID(uuidString: rawID)
        {
            autoSummaryPromptID = parsed
        }

        refreshKeyPresence()
    }

    // MARK: - API keys

    func refreshKeyPresence() {
        hasAPIKey = APIKeyStore.hasKey(for: configuration.provider)
    }

    func refreshAppleIntelligenceStatus() {
        appleIntelligenceStatus = AppleIntelligenceRunner.availabilityStatus
    }

    /// Where the CLI binary resolved to. Display-only: the run itself re-resolves and its
    /// failure names the missing command, so a stale value here can never cause a run.
    enum CLIStatus: Equatable {
        case unchecked
        case found(String)
        case missing
    }

    private(set) var cliStatus = CLIStatus.unchecked

    /// Locates the CLI off the main thread — resolution spawns a login shell, which is fast
    /// but not main-thread fast.
    func refreshCLIStatus() {
        cliStatus = .unchecked
        let command = configuration.cliCommand
        Task {
            let path = await Task.detached { HeadlessCLIRunner().resolve(command) }.value
            cliStatus = path.map(CLIStatus.found) ?? .missing
        }
    }

    /// Stores a key for the current provider. A blank value removes the stored one.
    func saveAPIKey(_ key: String) {
        guard APIKeyStore.setKey(key, for: configuration.provider) else {
            errorMessage = L10n.tr("키체인에 API 키를 저장하지 못했습니다.")
            return
        }
        refreshKeyPresence()
    }

    func removeAPIKey() {
        APIKeyStore.removeKey(for: configuration.provider)
        refreshKeyPresence()
    }

    // MARK: - Running a prompt

    /// Runs `prompt` against `recording` and returns the finished note, or `nil` if it failed
    /// or was cancelled.
    ///
    /// The caller saves the note rather than this object doing it, because the recording store
    /// belongs to `RecorderViewModel` and duplicating write access to it in two places is how
    /// two views end up saving conflicting copies.
    func run(
        _ prompt: IntelligencePrompt,
        on recording: Recording,
        question: String = "",
        notes: String = ""
    ) async -> IntelligenceNote? {
        guard !isRunning else { return nil }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            errorMessage = notReadyErrorMessage
            return nil
        }
        guard !recording.segments.isEmpty else {
            errorMessage = L10n.tr("전사된 내용이 없어 요약할 수 없습니다.")
            return nil
        }

        isRunning = true
        activeRecordingID = recording.id
        status = ""
        streamedText = ""
        errorMessage = nil
        runningPromptTitle = prompt.title
        defer {
            isRunning = false
            status = ""
            runTask = nil
        }

        // Read the key here rather than holding it in a property: it lives in memory only for
        // the duration of the request.
        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service

        let task = Task { @MainActor in
            do {
                for try await event in service.run(
                    prompt: prompt, on: recording, question: question, notes: notes,
                    configuration: configuration, apiKey: apiKey)
                {
                    switch event {
                    case .status(let text): self.status = text
                    case .text(let piece): self.streamedText += piece
                    }
                }
            } catch is CancellationError {
                // Cancelling is a user action, not a failure — leave the partial text visible.
            } catch {
                self.errorMessage = error.localizedDescription
                self.log.error("Prompt failed: \(error.localizedDescription)")
            }
        }
        runTask = task
        await task.value

        let text = streamedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, errorMessage == nil else { return nil }
        return IntelligenceNote(promptTitle: prompt.title, text: text, model: configuration.model)
    }

    /// Expands the user's personal meeting scratchpad notes (`recording.userMemo`) using the
    /// verified transcript as grounding context (Granola-style hybrid note enhancement).
    func enhanceNotes(on recording: Recording) async -> IntelligenceNote? {
        let memo = recording.trimmedUserMemo
        guard !memo.isEmpty else { return nil }
        return await run(PromptLibrary.enhanceNotes, on: recording, notes: memo)
    }

    /// Generates clickable topic chapters (`[MM:SS] Title`) for `recording`.
    func generateChapters(for recording: Recording) async -> [RecordingChapter]? {
        guard !isRunning else { return nil }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            errorMessage = notReadyErrorMessage
            return nil
        }
        guard !recording.segments.isEmpty else {
            errorMessage = L10n.tr("전사된 내용이 없어 챕터를 만들 수 없습니다.")
            return nil
        }

        isRunning = true
        activeRecordingID = recording.id
        status = L10n.tr("챕터 목차 생성 중…")
        streamedText = ""
        errorMessage = nil
        runningPromptTitle = ChapterGenerator.prompt.title
        defer {
            isRunning = false
            status = ""
            runTask = nil
        }

        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service
        var raw = ""

        let task = Task { @MainActor in
            do {
                for try await event in service.run(
                    prompt: ChapterGenerator.prompt,
                    on: recording,
                    configuration: configuration,
                    apiKey: apiKey)
                {
                    switch event {
                    case .status(let text): self.status = text
                    case .text(let piece): raw += piece
                    }
                }
            } catch is CancellationError {
            } catch {
                self.errorMessage = error.localizedDescription
                self.log.error("Chapter generation failed: \(error.localizedDescription)")
            }
        }
        runTask = task
        await task.value

        guard errorMessage == nil else { return nil }
        let chapters = ChapterGenerator.parse(raw, duration: recording.duration)
        if chapters.isEmpty {
            errorMessage = L10n.tr("chapters.error.empty")
            return nil
        }
        return chapters
    }

    /// Extracts structured action items (`ActionItem`) from `recording` using the configured LLM.
    func extractActionItems(for recording: Recording) async -> [ActionItem]? {
        guard !isRunning else { return nil }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            errorMessage = notReadyErrorMessage
            return nil
        }
        guard !recording.segments.isEmpty else {
            errorMessage = L10n.tr("전사된 내용이 없어 액션 아이템을 추출할 수 없습니다.")
            return nil
        }

        isRunning = true
        activeRecordingID = recording.id
        status = L10n.tr("액션 아이템 추출 중…")
        streamedText = ""
        errorMessage = nil
        runningPromptTitle = ActionItemExtractor.prompt.title
        defer {
            isRunning = false
            status = ""
            runTask = nil
        }

        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service
        var raw = ""

        let task = Task { @MainActor in
            do {
                for try await event in service.run(
                    prompt: ActionItemExtractor.prompt,
                    on: recording,
                    configuration: configuration,
                    apiKey: apiKey)
                {
                    switch event {
                    case .status(let text): self.status = text
                    case .text(let piece): raw += piece
                    }
                }
            } catch is CancellationError {
            } catch {
                self.errorMessage = error.localizedDescription
                self.log.error("Action item extraction failed: \(error.localizedDescription)")
            }
        }
        runTask = task
        await task.value

        guard errorMessage == nil else { return nil }
        return ActionItemExtractor.parseLLMOutput(raw)
    }

    // MARK: - Post-Transcription Automation

    /// Generates a short descriptive title for `recording` in the background without disturbing
    /// the AI panel's live stream state.
    func generateTitle(for recording: Recording) async -> String? {
        guard isReady, !recording.segments.isEmpty else { return nil }
        let apiKey = APIKeyStore.key(for: configuration.provider)
        var titleConfig = configuration
        titleConfig.maxOutputTokens = min(titleConfig.maxOutputTokens, 128)

        var raw = ""
        do {
            for try await event in service.run(
                prompt: PromptLibrary.titleGeneration,
                on: recording,
                configuration: titleConfig,
                apiKey: apiKey)
            {
                if case .text(let piece) = event { raw += piece }
            }
        } catch {
            log.warning("Auto-title failed: \(error.localizedDescription)")
            return nil
        }
        return PromptLibrary.cleanGeneratedTitle(raw)
    }

    /// Runs configured post-transcription AI automations (title generation and/or summary).
    func runPostTranscriptionAutomation(
        for recording: Recording,
        hasDefaultTitle: Bool,
        model: RecorderViewModel,
        overrideSummaryPromptID: UUID? = nil
    ) async {
        guard isReady, !recording.segments.isEmpty else { return }

        var current = recording
        if autoGenerateTitle && hasDefaultTitle {
            if let generated = await generateTitle(for: current),
                generated != current.title
            {
                await model.rename(current, to: generated)
                if let refreshed = model.recordings.first(where: { $0.id == current.id }) {
                    current = refreshed
                }
            }
        }

        let shouldSummarize = autoSummarize || overrideSummaryPromptID != nil
        if shouldSummarize, (current.notes ?? []).isEmpty, !isRunning {
            let targetPromptID = overrideSummaryPromptID ?? autoSummaryPromptID
            let prompt =
                prompts.first(where: { $0.id == targetPromptID })
                ?? PromptLibrary.builtIns[0]
            if let note = await run(prompt, on: current) {
                await model.addNote(note, to: current)
                clearOutput()
            }
        }
    }

    // MARK: - Translation

    /// Languages offered in the translate menu.
    ///
    /// A short curated list rather than every locale the system knows: the picker is for the
    /// handful of languages a meeting actually gets translated into, and a thousand-entry menu
    /// would make the common case slower, not more capable. Any other language is still
    /// reachable by writing a custom prompt.
    static let translationTargets = [
        "en", "ko", "ja", "zh-Hans", "es", "fr", "de", "pt", "vi", "th", "id", "ru",
    ]

    static func languageName(_ identifier: String) -> String {
        L10n.activeLocale.localizedString(forIdentifier: identifier) ?? identifier
    }

    private(set) var translationProgress: String = ""

    /// Translates the whole transcript, returning the result for the caller to save.
    func translate(_ recording: Recording, to languageIdentifier: String) async
        -> TranslatedTranscript?
    {
        guard !isRunning else { return nil }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            errorMessage = notReadyErrorMessage
            return nil
        }
        guard !recording.segments.isEmpty else {
            errorMessage = L10n.tr("전사된 내용이 없어 번역할 수 없습니다.")
            return nil
        }

        isRunning = true
        activeRecordingID = recording.id
        errorMessage = nil
        runningPromptTitle = L10n.tr("%@(으)로 번역", Self.languageName(languageIdentifier))
        translationProgress = ""
        defer {
            isRunning = false
            translationProgress = ""
            runTask = nil
        }

        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service

        var result: TranslatedTranscript?
        let task = Task { @MainActor in
            do {
                result = try await service.translate(
                    recording, to: languageIdentifier,
                    configuration: configuration, apiKey: apiKey
                ) { done, total in
                    Task { @MainActor in
                        self.translationProgress = L10n.tr("번역 중… (%d/%d)", done, total)
                    }
                }
            } catch is CancellationError {
                // Nothing to report: stopping was the user's choice.
            } catch {
                self.errorMessage = error.localizedDescription
                self.log.error("Translation failed: \(error.localizedDescription)")
            }
        }
        runTask = task
        await task.value

        guard let translation = result else { return nil }

        // A translation covering almost nothing is a failure wearing a success's clothes — say
        // so rather than saving a transcript that is still in the original language.
        let coverage = translation.coverage(of: recording.segments)
        if coverage < 0.5 {
            errorMessage = L10n.tr("translation.error.lowCoverage", Int(coverage * 100))
            return nil
        }
        return translation
    }

    func cancel() {
        runTask?.cancel()
        runTask = nil
    }

    func clearOutput() {
        streamedText = ""
        status = ""
        runningPromptTitle = ""
        activeRecordingID = nil
    }

    // MARK: - Cross-Meeting Q&A

    /// Streams an answer to `question` across recordings matched by `scope`.
    func askAcrossMeetings(
        question: String,
        recordings: [Recording],
        scope: CrossMeetingScope
    ) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAskingAcrossMeetings else { return }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            crossMeetingError = notReadyErrorMessage
            return
        }

        let selection = CrossMeetingContext.build(
            question: trimmed,
            recordings: recordings,
            scope: scope,
            characterLimit: configuration.provider.recommendedCrossMeetingLimit)

        guard !selection.recordings.isEmpty, !selection.contextText.isEmpty else {
            crossMeetingError = L10n.tr("crossMeeting.error.noSources")
            crossMeetingSources = []
            return
        }

        isAskingAcrossMeetings = true
        crossMeetingQuestion = trimmed
        crossMeetingAnswer = ""
        crossMeetingSources = selection.recordings
        crossMeetingError = nil
        defer {
            isAskingAcrossMeetings = false
            crossMeetingTask = nil
        }

        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service
        let contextText = selection.contextText

        let task = Task { @MainActor in
            do {
                for try await piece in service.askAcrossMeetings(
                    question: trimmed,
                    context: contextText,
                    configuration: configuration,
                    apiKey: apiKey)
                {
                    self.crossMeetingAnswer += piece
                }
            } catch is CancellationError {
                // Leave partial streamed answer visible on user cancel.
            } catch {
                self.crossMeetingError = error.localizedDescription
                self.log.error("Cross-meeting ask failed: \(error.localizedDescription)")
            }
        }
        crossMeetingTask = task
        await task.value
    }

    func cancelCrossMeetingAsk() {
        crossMeetingTask?.cancel()
        crossMeetingTask = nil
    }

    func clearCrossMeetingAsk() {
        cancelCrossMeetingAsk()
        crossMeetingQuestion = ""
        crossMeetingAnswer = ""
        crossMeetingSources = []
        crossMeetingError = nil
    }

    // MARK: - Live Mid-Meeting AI Copilot

    /// Runs a quick mid-meeting AI catch-up or custom question against the live caption buffer
    /// and live scratchpad memo without disturbing audio capture.
    func runLiveCopilot(
        mode: LiveCopilotMode,
        captionText: String,
        memo: String
    ) async {
        guard !isRunningLiveCopilot else { return }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            liveCopilotError = notReadyErrorMessage
            return
        }

        guard
            let userPrompt = LiveCopilot.userPrompt(
                mode: mode,
                liveCaption: captionText,
                memo: memo,
                characterLimit: configuration.provider.recommendedCrossMeetingLimit)
        else {
            liveCopilotError = L10n.tr("copilot.error.noContext")
            return
        }

        isRunningLiveCopilot = true
        liveCopilotTitle = mode.displayTitle
        liveCopilotAnswer = ""
        liveCopilotError = nil
        defer {
            isRunningLiveCopilot = false
            liveCopilotTask = nil
        }

        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service

        let task = Task { @MainActor in
            do {
                for try await piece in service.streamPrompt(
                    system: LiveCopilot.systemPrompt,
                    user: userPrompt,
                    configuration: configuration,
                    apiKey: apiKey)
                {
                    self.liveCopilotAnswer += piece
                }
            } catch is CancellationError {
            } catch {
                self.liveCopilotError = error.localizedDescription
                self.log.error("Live copilot failed: \(error.localizedDescription)")
            }
        }
        liveCopilotTask = task
        await task.value
    }

    func cancelLiveCopilot() {
        liveCopilotTask?.cancel()
        liveCopilotTask = nil
    }

    func clearLiveCopilot() {
        cancelLiveCopilot()
        liveCopilotTitle = ""
        liveCopilotAnswer = ""
        liveCopilotError = nil
    }

    // MARK: - Weekly Status Report

    func generateWeeklyReport(from analytics: WeeklyAnalytics) async {
        guard !isGeneratingWeeklyReport else { return }
        if configuration.provider.usesAppleIntelligence {
            refreshAppleIntelligenceStatus()
        }
        guard isReady else {
            weeklyReportError = notReadyErrorMessage
            return
        }
        guard
            let userPrompt = analytics.reportUserPrompt(
                characterLimit: configuration.provider.recommendedCrossMeetingLimit)
        else {
            weeklyReportError = L10n.tr("weekly.report.noMeetings")
            return
        }

        isGeneratingWeeklyReport = true
        weeklyReportText = ""
        weeklyReportError = nil
        defer {
            isGeneratingWeeklyReport = false
            weeklyReportTask = nil
        }

        let apiKey = APIKeyStore.key(for: configuration.provider)
        let configuration = configuration
        let service = service

        let task = Task { @MainActor in
            do {
                for try await piece in service.streamPrompt(
                    system: WeeklyAnalytics.reportSystemPrompt,
                    user: userPrompt,
                    configuration: configuration,
                    apiKey: apiKey)
                {
                    self.weeklyReportText += piece
                }
            } catch is CancellationError {
            } catch {
                self.weeklyReportError = error.localizedDescription
                self.log.error("Weekly report failed: \(error.localizedDescription)")
            }
        }
        weeklyReportTask = task
        await task.value
    }

    func cancelWeeklyReport() {
        weeklyReportTask?.cancel()
        weeklyReportTask = nil
    }

    // MARK: - Custom prompts

    @discardableResult
    func addCustomPrompt() -> IntelligencePrompt {
        let prompt = IntelligencePrompt(
            title: L10n.tr("새 프롬프트"),
            system: PromptLibrary.builtIns[0].system,
            template: L10n.tr("prompt.custom.defaultTemplate"))
        customPrompts.append(prompt)
        return prompt
    }

    /// Copies a built-in so it can be edited. Built-ins themselves stay untouched, which is
    /// what makes them a reliable fallback when an edited prompt stops working.
    @discardableResult
    func duplicate(_ prompt: IntelligencePrompt) -> IntelligencePrompt {
        let copy = IntelligencePrompt(
            title: L10n.tr("%@ 복사본", prompt.title),
            system: prompt.system,
            template: prompt.template)
        customPrompts.append(copy)
        return copy
    }

    func update(_ prompt: IntelligencePrompt) {
        guard let index = customPrompts.firstIndex(where: { $0.id == prompt.id }) else { return }
        customPrompts[index] = prompt
    }

    func deleteCustomPrompt(withID id: UUID) {
        customPrompts.removeAll { $0.id == id }
    }

    // MARK: - Persistence

    private func persistConfiguration() {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        UserDefaults.standard.set(data, forKey: Self.configurationKey)
    }

    private func persistCustomPrompts() {
        guard let data = try? JSONEncoder().encode(customPrompts) else { return }
        UserDefaults.standard.set(data, forKey: Self.promptsKey)
    }
}
