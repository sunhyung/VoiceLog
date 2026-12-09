import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceLogCore

/// Unified macOS Settings window (⌘,).
///
/// Consolidates low-frequency recording, transcription, vocabulary, dictation, watch-folder,
/// and AI settings out of the main sidebar so the primary window stays focused on recording
/// and reading transcripts.
struct AppSettingsView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    @Bindable var dictation: DictationController
    @Bindable var updater: UpdateController
    @Bindable var meetingMonitor: MeetingMonitor
    @Bindable var calendar: CalendarService
    @Bindable var globalHotkeys: GlobalHotkeysController
    @Bindable var floatingHUD: FloatingHUDController

    private enum SettingsCategory: String, CaseIterable, Identifiable {
        case recording
        case hotkeysAndDetection
        case automation
        case vocabulary
        case storage
        case aiProvider
        case aiPrompts

        var id: String { rawValue }

        var title: String {
            switch self {
            case .recording: return L10n.tr("녹음·전사")
            case .hotkeysAndDetection: return L10n.tr("settings.category.hotkeysAndDetection")
            case .automation: return L10n.tr("settings.category.automationAndIntegrations")
            case .vocabulary: return L10n.tr("사용자 사전")
            case .storage: return L10n.tr("storage.tab")
            case .aiProvider: return L10n.tr("AI 제공자")
            case .aiPrompts: return L10n.tr("프롬프트")
            }
        }

        var systemImage: String {
            switch self {
            case .recording: return "mic.fill"
            case .hotkeysAndDetection: return "command"
            case .automation: return "bolt.fill"
            case .vocabulary: return "character.book.closed.fill"
            case .storage: return "externaldrive.fill"
            case .aiProvider: return "sparkles"
            case .aiPrompts: return "text.badge.star"
            }
        }

        var tint: Color {
            switch self {
            case .recording: return .red
            case .hotkeysAndDetection: return .orange
            case .automation: return .blue
            case .vocabulary: return .teal
            case .storage: return .gray
            case .aiProvider: return .purple
            case .aiPrompts: return .indigo
            }
        }
    }

    @State private var selectedCategory: SettingsCategory = .recording
    @State private var mcpCopyConfirmation: String?
    @State private var syncConfirmation: String?
    @State private var storageNotice: String?
    @State private var isConfirmingAudioCleanup = false
    @State private var ruleTitleDraft = ""
    @State private var ruleAttendeeDraft = ""
    @State private var ruleTagsDraft = ""
    @State private var rulePinDraft = false
    @State private var rulePromptIDDraft: UUID? = nil
    @State private var ruleFeedback: String?

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsCategory.allCases, selection: $selectedCategory) { category in
                HStack(spacing: 9) {
                    Image(systemName: category.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(category.tint.gradient, in: RoundedRectangle(cornerRadius: 5))
                    Text(category.title)
                        .font(.callout)
                        .lineLimit(1)
                }
                .padding(.vertical, 2)
                .tag(category)
            }
            .listStyle(.sidebar)
            .frame(width: 190)

            Divider()

            Group {
                switch selectedCategory {
                case .recording:
                    recordingTab
                case .hotkeysAndDetection:
                    hotkeysAndDetectionTab
                case .automation:
                    automationTab
                case .vocabulary:
                    VocabularyEditorView(vocabulary: $model.vocabulary, showsDoneButton: false)
                case .storage:
                    storageTab
                case .aiProvider:
                    AIProviderSettingsView(intelligence: intelligence)
                case .aiPrompts:
                    AIPromptsSettingsView(intelligence: intelligence)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 740, height: 560)
    }

    // MARK: - Recording & Transcription

    private var recordingTab: some View {
        Form {
            Section(L10n.tr("화면 언어")) {
                Picker(L10n.tr("앱 표시 언어"), selection: $model.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                Text(L10n.tr("settings.language.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("녹음 기본값")) {
                Picker(L10n.tr("회의 유형"), selection: $model.meetingMode) {
                    ForEach(MeetingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Text(model.meetingMode.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker(L10n.tr("마이크"), selection: $model.selectedMicrophoneUID) {
                    Text(L10n.tr("시스템 기본값")).tag("")
                    ForEach(model.availableMicrophones) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                if model.meetingMode.capturesSystemAudio {
                    Picker(L10n.tr("시스템 오디오"), selection: $model.selectedSystemAudioAppBundleID) {
                        Text(L10n.tr("전체 시스템 오디오")).tag("")
                        if !model.selectedSystemAudioAppBundleID.isEmpty,
                            !model.availableAudioApps.contains(where: {
                                $0.bundleID == model.selectedSystemAudioAppBundleID
                            })
                        {
                            Text(
                                L10n.tr(
                                    "%@ (실행 중 아님)", model.selectedSystemAudioAppBundleID)
                            ).tag(model.selectedSystemAudioAppBundleID)
                        }
                        ForEach(model.availableAudioApps) { app in
                            Text(
                                app.isPlayingAudio
                                    ? L10n.tr("%@ (재생 중)", app.name) : app.name
                            ).tag(app.bundleID)
                        }
                    }
                    Text(L10n.tr("settings.systemAudioApp.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if model.availableLocales.isEmpty {
                    LabeledContent(L10n.tr("언어"), value: L10n.tr("불러오는 중…"))
                } else {
                    Picker(L10n.tr("언어"), selection: $model.localeIdentifier) {
                        ForEach(model.availableLocales, id: \.identifier) { locale in
                            Text(RecorderViewModel.displayName(for: locale))
                                .tag(locale.identifier(.bcp47))
                        }
                    }
                }

                if model.meetingMode.diarizesMicrophoneTrack || model.meetingMode.capturesSystemAudio
                {
                    Picker(L10n.tr("참석자 수"), selection: $model.expectedSpeakers) {
                        Text(L10n.tr("자동")).tag(0)
                        ForEach(2...12, id: \.self) { count in
                            Text(L10n.tr("%d명", count)).tag(count)
                        }
                    }
                    Text(
                        model.expectedSpeakers == 0
                            ? L10n.tr("settings.speakers.autoHint")
                            : L10n.tr("settings.speakers.fixedHint")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Section(L10n.tr("전사 엔진")) {
                Picker(L10n.tr("엔진"), selection: $model.transcriptionEngine) {
                    ForEach(TranscriptionEngine.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }
                Text(model.transcriptionEngine.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let error = model.modelErrorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button(L10n.tr("모델 다운로드 다시 시도")) {
                        Task { await model.prepareModels() }
                    }
                    .controlSize(.small)
                }

                Toggle(L10n.tr("녹음 중 실시간 캡션"), isOn: $model.showsLiveCaptions)
                Text(L10n.tr("settings.liveCaptions.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("정보")) {
                HStack {
                    LabeledContent(L10n.tr("버전"), value: "v\(updater.currentVersionString)")
                    Spacer()
                    Button(L10n.tr("업데이트 확인…")) {
                        updater.checkForUpdates()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(model.phase.isBusy)
        .onAppear {
            model.refreshMicrophones()
            model.refreshAudioApps()
        }
    }

    // MARK: - Hotkeys, Detection & Dictation

    private var hotkeysAndDetectionTab: some View {
        Form {
            Section(L10n.tr("settings.recordingSafety.section")) {
                Toggle(
                    L10n.tr("settings.recordingSafety.silenceWarning"),
                    isOn: $model.warnsOnAudioSilence)
                Text(L10n.tr("settings.recordingSafety.silenceWarningHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker(
                    L10n.tr("settings.recordingSafety.autoStop"),
                    selection: $model.autoStopSilenceMinutes
                ) {
                    Text(L10n.tr("끄기")).tag(0)
                    ForEach(RecorderViewModel.autoStopMinuteOptions.filter { $0 > 0 }, id: \.self) {
                        mins in
                        Text(L10n.tr("settings.recordingSafety.minutes", mins)).tag(mins)
                    }
                }
                Text(L10n.tr("settings.recordingSafety.autoStopHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(
                    L10n.tr("settings.recordingSafety.calendarEnd"),
                    isOn: $model.remindsOnCalendarEnd)
                Text(L10n.tr("settings.recordingSafety.calendarEndHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("화상 회의 자동 감지")) {
                Toggle(L10n.tr("회의 앱 마이크 사용 시 녹음 알림"), isOn: $meetingMonitor.isEnabled)
                Text(L10n.tr("settings.meetingDetector.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if meetingMonitor.isEnabled && meetingMonitor.notificationsDenied {
                    Label(
                        L10n.tr("settings.meetingDetector.notificationsDenied"),
                        systemImage: "bell.slash"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
            }

            Section(L10n.tr("캘린더 연동")) {
                Toggle(
                    L10n.tr("현재 캘린더 일정으로 제목·참석자 자동 채우기"),
                    isOn: $calendar.isEnabled)
                Text(L10n.tr("settings.calendar.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if calendar.isEnabled {
                    switch calendar.accessState {
                    case .authorized:
                        Label(
                            L10n.tr("캘린더 접근 허용됨"),
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.green)
                    case .notDetermined:
                        Button(L10n.tr("캘린더 접근 허용하기")) {
                            Task { _ = await calendar.requestAccess() }
                        }
                        .controlSize(.small)
                    case .denied:
                        HStack(spacing: 8) {
                            Label(
                                L10n.tr("캘린더 접근 권한 필요"),
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                            Spacer()
                            Button(L10n.tr("시스템 설정 열기")) {
                                calendar.openCalendarPrivacySettings()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            Section(L10n.tr("settings.hotkeysHUD.section")) {
                Toggle(L10n.tr("settings.hotkeys.toggle"), isOn: $globalHotkeys.isEnabled)
                if globalHotkeys.isEnabled {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("settings.hotkeys.list"))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if let error = globalHotkeys.lastError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Text(L10n.tr("settings.hotkeys.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(L10n.tr("settings.hud.toggle"), isOn: $floatingHUD.isEnabled)
                Text(L10n.tr("settings.hud.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("어디서나 받아쓰기 (F5)")) {
                Toggle(L10n.tr("F5 단축키로 받아쓰기 사용"), isOn: $dictation.isEnabled)

                if dictation.isEnabled {
                    Picker(L10n.tr("dictation.engine.label"), selection: $dictation.settings.engine) {
                        ForEach(DictationEngine.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    Text(dictation.settings.engine.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let variant = dictation.settings.engine.cohereVariant {
                        Picker(
                            L10n.tr("cohere.style.label"),
                            selection: $dictation.settings.cohereStyle
                        ) {
                            ForEach(CohereTranscriptStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }

                        HStack(spacing: 8) {
                            if dictation.isPreparingModel {
                                ProgressView().controlSize(.small)
                                Text(L10n.tr("cohere.model.downloading"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if dictation.isSelectedModelDownloaded {
                                Label(
                                    L10n.tr("cohere.model.ready"),
                                    systemImage: "checkmark.circle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.green)
                            } else {
                                Label(
                                    L10n.tr("cohere.model.needsDownload", variant.estimatedDownloadMB),
                                    systemImage: "arrow.down.circle"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Spacer()
                                Button(L10n.tr("cohere.model.downloadButton")) {
                                    Task { await dictation.prepareSelectedModel() }
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    if let dictationError = dictation.lastError {
                        Label(dictationError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Picker(L10n.tr("입력 방식"), selection: $dictation.settings.insertionMethod) {
                        ForEach(TextInsertionMethod.allCases) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    Text(dictation.settings.insertionMethod.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if dictation.needsAccessibility {
                        HStack(spacing: 8) {
                            Label(
                                L10n.tr("손쉬운 사용 권한 필요"),
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                            Spacer()
                            Button(L10n.tr("허용하기")) { dictation.requestAccessibilityPermission() }
                                .controlSize(.small)
                        }
                    } else {
                        Text(L10n.tr("F5를 눌러 말하고, 다시 눌러 끝내면 현재 앱에 입력됩니다."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            calendar.refreshAuthorizationStatus()
        }
    }

    // MARK: - Automation, Rules & Integrations

    private var automationTab: some View {
        Form {
            Section(L10n.tr("rules.section.title")) {
                if model.autoRules.isEmpty {
                    Text(L10n.tr("rules.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.autoRules) { rule in
                        HStack(spacing: 8) {
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { rule.isEnabled },
                                    set: { _ in model.toggleAutoRule(id: rule.id) })
                            )
                            .labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name.isEmpty ? rule.titleContains : rule.name)
                                    .font(.callout.weight(.medium))
                                Text(ruleSummary(rule))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                model.deleteAutoRule(id: rule.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField(
                            "", text: $ruleTitleDraft,
                            prompt: Text(L10n.tr("rules.titleKeyword"))
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)

                        TextField(
                            "", text: $ruleAttendeeDraft,
                            prompt: Text(L10n.tr("rules.attendeeKeyword"))
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 10) {
                        TextField(
                            "", text: $ruleTagsDraft,
                            prompt: Text(L10n.tr("rules.tagsPlaceholder"))
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)

                        Toggle(L10n.tr("rules.pinToggle"), isOn: $rulePinDraft)
                            .toggleStyle(.checkbox)
                            .fixedSize()
                    }

                    HStack(spacing: 8) {
                        Text(L10n.tr("rules.promptPicker"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize()

                        Picker("", selection: $rulePromptIDDraft) {
                            Text(L10n.tr("rules.promptNone")).tag(UUID?.none)
                            ForEach(intelligence.prompts) { prompt in
                                Text(prompt.title).tag(Optional(prompt.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)

                        Spacer(minLength: 8)

                        Button(L10n.tr("rules.addButton")) {
                            addRuleFromDraft()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!canAddDraftRule)
                    }
                }
                .padding(.vertical, 2)

                if !model.autoRules.isEmpty {
                    HStack {
                        Button(L10n.tr("rules.applyAll")) {
                            Task {
                                let count = await model.applyAutoRulesToAllRecordings()
                                let msg = L10n.tr("rules.appliedToast", count)
                                ruleFeedback = msg
                                try? await Task.sleep(for: .seconds(3))
                                if ruleFeedback == msg { ruleFeedback = nil }
                            }
                        }
                        .controlSize(.small)
                        if let ruleFeedback {
                            Label(ruleFeedback, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }
            }

            Section(L10n.tr("화자 음성 프로필")) {
                if model.voiceprints.profiles.isEmpty {
                    Text(L10n.tr("settings.voiceprints.empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.voiceprints.profiles) { profile in
                        VoiceprintProfileRow(
                            profile: profile,
                            onRename: { newName in
                                Task { await model.renameVoiceprint(id: profile.id, to: newName) }
                            },
                            onDelete: {
                                Task { await model.deleteVoiceprint(id: profile.id) }
                            })
                    }
                    Text(L10n.tr("settings.voiceprints.hint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(L10n.tr("전사 완료 후 AI 자동 실행")) {
                Toggle(L10n.tr("AI 자동 제목 생성"), isOn: $intelligence.autoGenerateTitle)
                Toggle(L10n.tr("AI 자동 요약 실행"), isOn: $intelligence.autoSummarize)

                if intelligence.autoSummarize {
                    Picker(L10n.tr("요약 프롬프트"), selection: $intelligence.autoSummaryPromptID) {
                        ForEach(intelligence.prompts) { prompt in
                            Text(prompt.title).tag(prompt.id)
                        }
                    }
                }

                Text(
                    intelligence.isReady
                        ? L10n.tr(
                            "settings.autoAI.ready",
                            intelligence.configuration.provider.displayName)
                        : L10n.tr("settings.autoAI.notReady")
                )
                .font(.caption)
                .foregroundStyle(intelligence.isReady ? Color.secondary : Color.orange)
            }

            Section(L10n.tr("로컬 MCP 서버 (Claude · Cursor 연동)")) {
                let binaryPath = mcpBinaryPath
                VStack(alignment: .leading, spacing: 6) {
                    Text(binaryPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    HStack(spacing: 8) {
                        Button(L10n.tr("Claude Code 명령어 복사")) {
                            copyMCPConfig(
                                "claude mcp add voicelog -- \"\(binaryPath)\"",
                                label: L10n.tr("명령어 복사됨"))
                        }
                        .controlSize(.small)

                        Button(L10n.tr("MCP JSON 복사")) {
                            let json = """
                                {
                                  "mcpServers": {
                                    "voicelog": {
                                      "command": "\(binaryPath)"
                                    }
                                  }
                                }
                                """
                            copyMCPConfig(json, label: L10n.tr("JSON 복사됨"))
                        }
                        .controlSize(.small)

                        if let confirmation = mcpCopyConfirmation {
                            Label(confirmation, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }
                Text(L10n.tr("settings.mcp.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("감시 폴더 자동 전사")) {
                HStack {
                    if let folder = model.watchFolderURL {
                        Label(folder.lastPathComponent, systemImage: "folder.fill.badge.gearshape")
                            .help(folder.path)
                    } else {
                        Label(L10n.tr("감시 폴더 없음"), systemImage: "folder.badge.gearshape")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isWatchingFolder ? L10n.tr("폴더 바꾸기…") : L10n.tr("폴더 선택…")) {
                        chooseWatchFolder()
                    }
                    if model.isWatchingFolder {
                        Button(L10n.tr("중지"), role: .destructive) {
                            model.setWatchFolder(nil)
                        }
                    }
                }
                Text(L10n.tr("선택한 폴더에 새로 들어오는 오디오·비디오 파일을 자동으로 가져와 전사합니다."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("자동 Markdown 폴더 동기화")) {
                HStack {
                    if let folder = model.autoSyncFolderURL {
                        Label(folder.lastPathComponent, systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard")
                            .help(folder.path)
                    } else {
                        Label(L10n.tr("동기화 폴더 없음"), systemImage: "folder")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isAutoSyncEnabled ? L10n.tr("폴더 바꾸기…") : L10n.tr("폴더 선택…")) {
                        chooseAutoSyncFolder()
                    }
                    if model.isAutoSyncEnabled {
                        Button(L10n.tr("지금 전체 동기화")) {
                            Task {
                                let count = await model.syncAllToMarkdownFolder()
                                let msg = L10n.tr("settings.autoSync.syncedCount", count)
                                syncConfirmation = msg
                                try? await Task.sleep(for: .seconds(3))
                                if syncConfirmation == msg { syncConfirmation = nil }
                            }
                        }
                        Button(L10n.tr("중지"), role: .destructive) {
                            model.setAutoSyncFolder(nil)
                        }
                    }
                }
                if let confirmation = syncConfirmation {
                    Label(confirmation, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Text(L10n.tr("settings.autoSync.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("영상 링크 가져오기")) {
                if model.isYouTubeToolAvailable {
                    Label(L10n.tr("yt-dlp 사용 가능"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                } else {
                    Label(
                        L10n.tr("yt-dlp이 설치되어 있지 않습니다."),
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange)
                    Text(L10n.tr("settings.ytdlp.installHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            calendar.refreshAuthorizationStatus()
        }
    }

    // MARK: - Storage & Backup

    private var storageTab: some View {
        let summary = model.storageSummary
        return Form {
            Section(L10n.tr("storage.location.section")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(
                            systemName: model.isUsingICloudDrive
                                ? "icloud.fill"
                                : (model.isUsingCustomLibraryRoot ? "folder.fill" : "internaldrive")
                        )
                        .foregroundStyle(model.isUsingICloudDrive ? Color.accentColor : .secondary)
                        Text(model.libraryRootURL.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        Button(L10n.tr("storage.location.reveal")) {
                            NSWorkspace.shared.activateFileViewerSelecting([model.libraryRootURL])
                        }
                        .controlSize(.small)

                        Button(L10n.tr("storage.location.change")) {
                            chooseLibraryFolder()
                        }
                        .controlSize(.small)
                        .disabled(model.isRunningStorageOperation || model.phase.isBusy)

                        if let icloudURL = RecordingStore.iCloudDriveRootURL,
                            !model.isUsingICloudDrive
                        {
                            Button(L10n.tr("storage.location.useICloud")) {
                                Task {
                                    let copied = await model.setLibraryRoot(
                                        icloudURL, migrateExisting: true)
                                    showStorageNotice(
                                        L10n.tr("storage.location.switchedToast", copied))
                                }
                            }
                            .controlSize(.small)
                            .disabled(model.isRunningStorageOperation || model.phase.isBusy)
                        }

                        if model.isUsingCustomLibraryRoot {
                            Button(L10n.tr("storage.location.resetDefault")) {
                                Task {
                                    let copied = await model.setLibraryRoot(
                                        nil, migrateExisting: true)
                                    showStorageNotice(
                                        L10n.tr("storage.location.switchedToast", copied))
                                }
                            }
                            .controlSize(.small)
                            .disabled(model.isRunningStorageOperation || model.phase.isBusy)
                        }
                    }
                }
                Text(L10n.tr("storage.location.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.tr("storage.section.overview")) {
                LabeledContent(L10n.tr("storage.metric.recordings")) {
                    Text(L10n.tr("storage.countFormat", summary.recordingCount))
                        .monospacedDigit()
                }
                LabeledContent(L10n.tr("storage.metric.totalSize")) {
                    Text(formattedBytes(summary.totalBytes))
                        .monospacedDigit()
                }
                LabeledContent(L10n.tr("storage.metric.audioSize")) {
                    Text(formattedBytes(summary.audioBytes))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Section(L10n.tr("storage.section.optimize")) {
                Toggle(
                    L10n.tr("전사 완료 후 오디오 자동 압축 (.m4a)"),
                    isOn: $model.compressesAudioAfterTranscription)
                Text(L10n.tr("settings.compressAudio.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("storage.wav.title"))
                            .font(.callout)
                        Text(
                            summary.wavRecordingCount > 0
                                ? L10n.tr(
                                    "storage.wav.savings",
                                    summary.wavRecordingCount,
                                    formattedBytes(summary.estimatedSavingsBytes))
                                : L10n.tr("storage.wav.none")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.tr("storage.wav.button")) {
                        Task {
                            let count = await model.compressAllWAVRecordings()
                            showStorageNotice(L10n.tr("storage.wav.done", count))
                        }
                    }
                    .disabled(
                        summary.wavRecordingCount == 0 || model.isRunningStorageOperation
                            || model.phase.isBusy)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("storage.archiveAudio.title"))
                            .font(.callout)
                        Text(
                            summary.olderAudioRecordingCount > 0
                                ? L10n.tr(
                                    "storage.archiveAudio.detail",
                                    summary.olderAudioRecordingCount,
                                    formattedBytes(summary.olderAudioBytes))
                                : L10n.tr("storage.archiveAudio.none")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.tr("storage.archiveAudio.button"), role: .destructive) {
                        isConfirmingAudioCleanup = true
                    }
                    .disabled(
                        summary.olderAudioRecordingCount == 0 || model.isRunningStorageOperation
                            || model.phase.isBusy)
                }
            }

            Section(L10n.tr("storage.section.backup")) {
                HStack(spacing: 10) {
                    Button(L10n.tr("storage.backup.create")) {
                        exportLibraryBackup()
                    }
                    .disabled(model.isRunningStorageOperation || model.phase.isBusy)

                    Button(L10n.tr("storage.backup.restore")) {
                        importLibraryBackup()
                    }
                    .disabled(model.isRunningStorageOperation || model.phase.isBusy)

                    if model.isRunningStorageOperation {
                        ProgressView().controlSize(.small)
                    }
                }
                if let notice = storageNotice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Text(L10n.tr("storage.backup.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            await model.refreshStorageSummary()
        }
        .confirmationDialog(
            L10n.tr("storage.archiveAudio.confirmTitle", summary.olderAudioRecordingCount),
            isPresented: $isConfirmingAudioCleanup,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("storage.archiveAudio.confirmButton"), role: .destructive) {
                Task {
                    let result = await model.deleteAudioOlderThan(days: 30)
                    showStorageNotice(
                        L10n.tr(
                            "storage.archiveAudio.done",
                            result.cleanedCount,
                            formattedBytes(result.freedBytes)))
                }
            }
            Button(L10n.tr("취소"), role: .cancel) {}
        } message: {
            Text(L10n.tr("storage.archiveAudio.confirmMessage"))
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private func showStorageNotice(_ message: String) {
        storageNotice = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if storageNotice == message { storageNotice = nil }
        }
    }

    private func exportLibraryBackup() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "VoiceLog-Backup-\(formatter.string(from: Date())).zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            if let count = await model.createLibraryBackup(to: url) {
                showStorageNotice(L10n.tr("storage.backup.createdToast", count))
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func importLibraryBackup() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        panel.prompt = L10n.tr("storage.backup.restore")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            if let count = await model.restoreLibraryBackup(from: url) {
                showStorageNotice(L10n.tr("storage.backup.restoredToast", count))
            }
        }
    }

    private func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.tr("storage.location.choosePrompt")
        panel.message = L10n.tr("storage.location.chooseMessage")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            let copied = await model.setLibraryRoot(url, migrateExisting: true)
            showStorageNotice(L10n.tr("storage.location.switchedToast", copied))
        }
    }

    private var canAddDraftRule: Bool {
        let hasCond =
            !ruleTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !ruleAttendeeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAction =
            !parsedDraftTags.isEmpty || rulePinDraft || rulePromptIDDraft != nil
        return hasCond && hasAction
    }

    private var parsedDraftTags: [String] {
        ruleTagsDraft
            .split(separator: ",")
            .compactMap { Recording.normalizedTag(String($0)) }
    }

    private func addRuleFromDraft() {
        let titleKw = ruleTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attKw = ruleAttendeeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = !titleKw.isEmpty ? titleKw : attKw
        let rule = AutoClassificationRule(
            name: name,
            titleContains: titleKw,
            attendeeContains: attKw,
            tagsToAdd: parsedDraftTags,
            pinRecording: rulePinDraft,
            summaryPromptID: rulePromptIDDraft)
        model.addAutoRule(rule)
        ruleTitleDraft = ""
        ruleAttendeeDraft = ""
        ruleTagsDraft = ""
        rulePinDraft = false
        rulePromptIDDraft = nil
    }

    private func ruleSummary(_ rule: AutoClassificationRule) -> String {
        var conds: [String] = []
        if !rule.titleContains.isEmpty { conds.append("\"\(rule.titleContains)\"") }
        if !rule.attendeeContains.isEmpty { conds.append("@\(rule.attendeeContains)") }
        var actions: [String] = rule.tagsToAdd.map { "#\($0)" }
        if rule.pinRecording { actions.append(L10n.tr("고정됨")) }
        if let pid = rule.summaryPromptID,
            let prompt = intelligence.prompts.first(where: { $0.id == pid })
        {
            actions.append(prompt.title)
        }
        return "\(conds.joined(separator: " + ")) → \(actions.joined(separator: ", "))"
    }

    private var mcpBinaryPath: String {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/voicelog-mcp").path
        if FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return "/Applications/VoiceLog.app/Contents/Helpers/voicelog-mcp"
    }

    private func copyMCPConfig(_ value: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        mcpCopyConfirmation = label
        Task {
            try? await Task.sleep(for: .seconds(2))
            if mcpCopyConfirmation == label { mcpCopyConfirmation = nil }
        }
    }

    private func chooseWatchFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("감시 시작")
        panel.message = L10n.tr("이 폴더에 들어오는 오디오·비디오 파일이 자동으로 전사됩니다.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.setWatchFolder(url)
    }

    private func chooseAutoSyncFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("동기화 폴더 선택")
        panel.message = L10n.tr("settings.autoSync.panelMessage")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.setAutoSyncFolder(url)
    }
}

private struct VoiceprintProfileRow: View {
    let profile: VoiceprintProfile
    let onRename: (String) -> Void
    let onDelete: () -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.wave.2.fill")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            TextField("", text: $draft, prompt: Text(L10n.tr("이름")))
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { commit() }
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
            Spacer()
            Text(L10n.tr("voiceprint.sampleCount", profile.sampleCount))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("삭제"))
            .accessibilityLabel(L10n.tr("음성 프로필 삭제"))
        }
        .onAppear { draft = profile.name }
        .onChange(of: profile.name) { _, newName in
            if !isFocused { draft = newName }
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draft = profile.name
            return
        }
        guard trimmed != profile.name else { return }
        onRename(trimmed)
    }
}

// MARK: - Shared Vocabulary Editor

/// Edits the glossary of names/jargon and explicit 1:1 replacement rules.
///
/// Embedded directly in the unified Settings window and also presented as a sheet from the
/// sidebar's quick recording settings popover.
struct VocabularyEditorView: View {
    @Binding var vocabulary: Vocabulary
    var showsDoneButton: Bool = true
    @Environment(\.dismiss) private var dismiss

    private enum SheetTab: String, CaseIterable, Identifiable {
        case terms
        case replacements
        var id: String { rawValue }
        var title: String {
            switch self {
            case .terms: return L10n.tr("등록 용어")
            case .replacements: return L10n.tr("치환 규칙")
            }
        }
    }

    @State private var selectedTab: SheetTab = .terms
    @State private var draft = ""
    @State private var patternDraft = ""
    @State private var replacementDraft = ""
    @FocusState private var isDraftFocused: Bool
    @FocusState private var isPatternFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if showsDoneButton {
                    Text(L10n.tr("사용자 사전"))
                        .font(.headline)
                }
                Spacer()
                Picker(L10n.tr("사전 구분"), selection: $selectedTab) {
                    ForEach(SheetTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                if !showsDoneButton {
                    Spacer()
                }
            }

            if selectedTab == .terms {
                Text(L10n.tr("vocab.terms.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    TextField(L10n.tr("낱말 또는 문구"), text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isDraftFocused)
                        .onSubmit(add)
                    Button(L10n.tr("추가"), action: add)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if vocabulary.entries.isEmpty {
                    Text(L10n.tr("아직 등록된 낱말이 없습니다."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    List {
                        ForEach($vocabulary.entries) { $entry in
                            HStack {
                                TextField(L10n.tr("낱말"), text: $entry.text)
                                    .textFieldStyle(.plain)
                                Button {
                                    vocabulary.entries.removeAll { $0.id == entry.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help(L10n.tr("삭제"))
                                .accessibilityLabel(L10n.tr("용어 삭제"))
                            }
                        }
                    }
                }

                if let prompt = VocabularyPrompt.text(for: vocabulary.phrases),
                    prompt.count < vocabulary.phrases.joined(separator: ", ").count
                {
                    Label(
                        L10n.tr("vocab.terms.truncatedHint"),
                        systemImage: "info.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            } else {
                Text(L10n.tr("vocab.replacements.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    TextField(L10n.tr("오인식 (예: 기톱)"), text: $patternDraft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isPatternFocused)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    TextField(L10n.tr("올바른 표기 (예: GitHub)"), text: $replacementDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addReplacement)
                    Button(L10n.tr("추가"), action: addReplacement)
                        .disabled(
                            patternDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || replacementDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    .isEmpty
                        )
                }

                if vocabulary.replacements.isEmpty {
                    Text(L10n.tr("아직 등록된 치환 규칙이 없습니다."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    List {
                        ForEach($vocabulary.replacements) { $rule in
                            HStack {
                                TextField(L10n.tr("오인식"), text: $rule.pattern)
                                    .textFieldStyle(.plain)
                                Image(systemName: "arrow.right")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                                TextField(L10n.tr("올바른 표기"), text: $rule.replacement)
                                    .textFieldStyle(.plain)
                                Button {
                                    vocabulary.replacements.removeAll { $0.id == rule.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help(L10n.tr("삭제"))
                                .accessibilityLabel(L10n.tr("치환 규칙 삭제"))
                            }
                        }
                    }
                }
            }

            if showsDoneButton {
                HStack {
                    Spacer()
                    Button(L10n.tr("완료")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 460, minHeight: 340)
        .onAppear { isDraftFocused = true }
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        vocabulary.entries.append(VocabularyEntry(text: text))
        draft = ""
        isDraftFocused = true
    }

    private func addReplacement() {
        let pat = patternDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let rep = replacementDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pat.isEmpty, !rep.isEmpty else { return }
        vocabulary.replacements.append(VocabularyReplacement(pattern: pat, replacement: rep))
        patternDraft = ""
        replacementDraft = ""
        isPatternFocused = true
    }
}
