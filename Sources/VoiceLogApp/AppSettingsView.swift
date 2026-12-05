import AppKit
import SwiftUI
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

    @State private var mcpCopyConfirmation: String?

    var body: some View {
        TabView {
            recordingTab
                .tabItem { Label("녹음·전사", systemImage: "mic") }

            VocabularyEditorView(vocabulary: $model.vocabulary, showsDoneButton: false)
                .tabItem { Label("사용자 사전", systemImage: "character.book.closed") }

            automationTab
                .tabItem { Label("자동화", systemImage: "bolt") }

            AIProviderSettingsView(intelligence: intelligence)
                .tabItem { Label("AI 제공자", systemImage: "sparkles") }

            AIPromptsSettingsView(intelligence: intelligence)
                .tabItem { Label("프롬프트", systemImage: "text.badge.star") }
        }
        .frame(width: 560, height: 480)
    }

    // MARK: - Recording & Transcription

    private var recordingTab: some View {
        Form {
            Section("녹음 기본값") {
                Picker("회의 유형", selection: $model.meetingMode) {
                    ForEach(MeetingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Text(model.meetingMode.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("마이크", selection: $model.selectedMicrophoneUID) {
                    Text("시스템 기본값").tag("")
                    ForEach(model.availableMicrophones) { device in
                        Text(device.name).tag(device.uid)
                    }
                }

                if model.availableLocales.isEmpty {
                    LabeledContent("언어", value: "불러오는 중…")
                } else {
                    Picker("언어", selection: $model.localeIdentifier) {
                        ForEach(model.availableLocales, id: \.identifier) { locale in
                            Text(RecorderViewModel.displayName(for: locale))
                                .tag(locale.identifier(.bcp47))
                        }
                    }
                }

                if model.meetingMode.diarizesMicrophoneTrack || model.meetingMode.capturesSystemAudio
                {
                    Picker("참석자 수", selection: $model.expectedSpeakers) {
                        Text("자동").tag(0)
                        ForEach(2...12, id: \.self) { count in
                            Text("\(count)명").tag(count)
                        }
                    }
                    Text(
                        model.expectedSpeakers == 0
                            ? "자동 판정은 참석자를 한 명으로 합치는 경우가 있습니다. 인원을 알면 지정하세요."
                            : "말수가 적은 사람도 포함해 세어 주세요."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Section("전사 엔진") {
                Picker("엔진", selection: $model.transcriptionEngine) {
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
                    Button("모델 다운로드 다시 시도") {
                        Task { await model.prepareModels() }
                    }
                    .controlSize(.small)
                }

                Toggle("녹음 중 실시간 캡션", isOn: $model.showsLiveCaptions)
                Text("Apple 음성 인식으로 실시간 표시합니다. 저장되는 전사문은 위 엔진이 만듭니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("저장 공간") {
                Toggle("전사 완료 후 오디오 자동 압축 (.m4a)", isOn: $model.compressesAudioAfterTranscription)
                Text("전사가 끝난 WAV 녹음을 32 kbps AAC(.m4a)로 변환해 저장 공간을 약 88% 절약합니다. 다시 처리 기능도 그대로 동작합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .disabled(model.phase.isBusy)
        .onAppear { model.refreshMicrophones() }
    }

    // MARK: - Dictation & Watch Folder

    private var automationTab: some View {
        Form {
            Section("전사 완료 후 AI 자동 실행") {
                Toggle("AI 자동 제목 생성", isOn: $intelligence.autoGenerateTitle)
                Toggle("AI 자동 요약 실행", isOn: $intelligence.autoSummarize)

                if intelligence.autoSummarize {
                    Picker("요약 프롬프트", selection: $intelligence.autoSummaryPromptID) {
                        ForEach(intelligence.prompts) { prompt in
                            Text(prompt.title).tag(prompt.id)
                        }
                    }
                }

                Text(
                    intelligence.isReady
                        ? "전사가 끝나면 설정된 AI 제공자(\(intelligence.configuration.provider.displayName))로 자동 실행됩니다."
                        : "AI 제공자가 아직 설정되지 않았습니다. 'AI 제공자' 탭에서 설정하면 동작합니다."
                )
                .font(.caption)
                .foregroundStyle(intelligence.isReady ? Color.secondary : Color.orange)
            }

            Section("로컬 MCP 서버 (Claude · Cursor 연동)") {
                let binaryPath = mcpBinaryPath
                VStack(alignment: .leading, spacing: 6) {
                    Text(binaryPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    HStack(spacing: 8) {
                        Button("Claude Code 명령어 복사") {
                            copyMCPConfig("claude mcp add voicelog -- \"\(binaryPath)\"", label: "명령어 복사됨")
                        }
                        .controlSize(.small)

                        Button("MCP JSON 복사") {
                            let json = """
                                {
                                  "mcpServers": {
                                    "voicelog": {
                                      "command": "\(binaryPath)"
                                    }
                                  }
                                }
                                """
                            copyMCPConfig(json, label: "JSON 복사됨")
                        }
                        .controlSize(.small)

                        if let confirmation = mcpCopyConfirmation {
                            Label(confirmation, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }
                Text("읽기 전용 로컬 stdio MCP 서버입니다. Claude Code, Claude Desktop, Cursor에서 저장된 녹음과 전사문을 검색·조회할 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("어디서나 받아쓰기 (F5)") {
                Toggle("F5 단축키로 받아쓰기 사용", isOn: $dictation.isEnabled)

                if dictation.isEnabled {
                    Picker("입력 방식", selection: $dictation.settings.insertionMethod) {
                        ForEach(TextInsertionMethod.allCases) { method in
                            Text(method.displayName).tag(method)
                        }
                    }
                    Text(dictation.settings.insertionMethod.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if dictation.needsAccessibility {
                        HStack(spacing: 8) {
                            Label("손쉬운 사용 권한 필요", systemImage: "exclamationmark.triangle")
                                .font(.caption)
                                .foregroundStyle(Color.orange)
                            Spacer()
                            Button("허용하기") { dictation.requestAccessibilityPermission() }
                                .controlSize(.small)
                        }
                    } else {
                        Text("F5를 눌러 말하고, 다시 눌러 끝내면 현재 앱에 입력됩니다.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("감시 폴더 자동 전사") {
                HStack {
                    if let folder = model.watchFolderURL {
                        Label(folder.lastPathComponent, systemImage: "folder.fill.badge.gearshape")
                            .help(folder.path)
                    } else {
                        Label("감시 폴더 없음", systemImage: "folder.badge.gearshape")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isWatchingFolder ? "폴더 바꾸기…" : "폴더 선택…") {
                        chooseWatchFolder()
                    }
                    if model.isWatchingFolder {
                        Button("중지", role: .destructive) {
                            model.setWatchFolder(nil)
                        }
                    }
                }
                Text("선택한 폴더에 새로 들어오는 오디오·비디오 파일을 자동으로 가져와 전사합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("영상 링크 가져오기") {
                if model.isYouTubeToolAvailable {
                    Label("yt-dlp 사용 가능", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                } else {
                    Label("yt-dlp이 설치되어 있지 않습니다.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text("터미널에서 `brew install yt-dlp`를 실행하면 영상 링크 가져오기를 쓸 수 있습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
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
        panel.prompt = "감시 시작"
        panel.message = "이 폴더에 들어오는 오디오·비디오 파일이 자동으로 전사됩니다."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.setWatchFolder(url)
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
        case terms = "등록 용어"
        case replacements = "치환 규칙"
        var id: String { rawValue }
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
                    Text("사용자 사전")
                        .font(.headline)
                }
                Spacer()
                Picker("사전 구분", selection: $selectedTab) {
                    ForEach(SheetTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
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
                Text(
                    "회의에 나오는 사람 이름, 제품명, 사내 용어를 등록하세요. 전사할 때 이 낱말들을 우선해서 알아듣습니다."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    TextField("낱말 또는 문구", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isDraftFocused)
                        .onSubmit(add)
                    Button("추가", action: add)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if vocabulary.entries.isEmpty {
                    Text("아직 등록된 낱말이 없습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    List {
                        ForEach($vocabulary.entries) { $entry in
                            HStack {
                                TextField("낱말", text: $entry.text)
                                    .textFieldStyle(.plain)
                                Button {
                                    vocabulary.entries.removeAll { $0.id == entry.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("삭제")
                                .accessibilityLabel("용어 삭제")
                            }
                        }
                    }
                }

                if let prompt = VocabularyPrompt.text(for: vocabulary.phrases),
                    prompt.count < vocabulary.phrases.joined(separator: ", ").count
                {
                    Label(
                        "낱말이 많아 앞에서부터 일부만 전달됩니다. 중요한 낱말을 위로 올려 두세요.",
                        systemImage: "info.circle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            } else {
                Text(
                    "자주 오인식되는 발음과 올바른 표기를 지정하세요. 전사 후 해당 패턴을 100% 치환합니다 (예: 기톱 ➔ GitHub)."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    TextField("오인식 (예: 기톱)", text: $patternDraft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isPatternFocused)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    TextField("올바른 표기 (예: GitHub)", text: $replacementDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addReplacement)
                    Button("추가", action: addReplacement)
                        .disabled(
                            patternDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || replacementDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    .isEmpty
                        )
                }

                if vocabulary.replacements.isEmpty {
                    Text("아직 등록된 치환 규칙이 없습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    List {
                        ForEach($vocabulary.replacements) { $rule in
                            HStack {
                                TextField("오인식", text: $rule.pattern)
                                    .textFieldStyle(.plain)
                                Image(systemName: "arrow.right")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                                TextField("올바른 표기", text: $rule.replacement)
                                    .textFieldStyle(.plain)
                                Button {
                                    vocabulary.replacements.removeAll { $0.id == rule.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("삭제")
                                .accessibilityLabel("치환 규칙 삭제")
                            }
                        }
                    }
                }
            }

            if showsDoneButton {
                HStack {
                    Spacer()
                    Button("완료") { dismiss() }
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
