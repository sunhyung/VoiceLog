import AppKit
import SwiftUI
import VoiceLogCore

/// Provider, model, key, and the prompt library.
///
/// Opened as a sheet from the AI panel's gear button; the app's unified Settings window (⌘,)
/// embeds ``AIProviderSettingsView`` and ``AIPromptsSettingsView`` directly as top-level tabs.
struct AISettingsView: View {
    @Bindable var intelligence: IntelligenceViewModel
    var showsDoneButton = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                AIProviderSettingsView(intelligence: intelligence)
                    .tabItem { Label(L10n.tr("제공자"), systemImage: "server.rack") }
                AIPromptsSettingsView(intelligence: intelligence)
                    .tabItem { Label(L10n.tr("프롬프트"), systemImage: "text.badge.star") }
            }
            .padding(.top, 10)

            if showsDoneButton {
                Divider()
                HStack {
                    Spacer()
                    Button(L10n.tr("완료")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(12)
            }
        }
        .frame(minWidth: 520, minHeight: 460)
    }
}

/// LLM provider, endpoint, API key / CLI command, and output token settings.
struct AIProviderSettingsView: View {
    @Bindable var intelligence: IntelligenceViewModel
    @State private var keyDraft = ""

    var body: some View {
        Form {
            Section {
                Picker(L10n.tr("제공자"), selection: $intelligence.configuration.provider) {
                    // Local first, and visibly separated: choosing between "stays on this Mac"
                    // and "goes to someone's server" is the decision that actually matters here.
                    Section(L10n.tr("이 Mac에서 실행")) {
                        ForEach(LLMProvider.allCases.filter(\.isLocal)) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    Section(L10n.tr("클라우드")) {
                        ForEach(LLMProvider.allCases.filter { !$0.isLocal }) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                }

                Label(
                    intelligence.configuration.provider.summary,
                    systemImage: intelligence.configuration.provider.isLocal
                        ? "lock.fill" : "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(
                    intelligence.configuration.provider.isLocal ? Color.secondary : Color.orange)

                if !intelligence.configuration.provider.usesAppleIntelligence {
                    TextField(L10n.tr("모델"), text: $intelligence.configuration.model)
                    if !intelligence.configuration.provider.usesHeadlessCLI {
                        TextField(
                            L10n.tr("엔드포인트 (비우면 기본값)"),
                            text: $intelligence.configuration.baseURLOverride,
                            prompt: Text(intelligence.configuration.provider.defaultBaseURL))
                    }
                }
            }

            if intelligence.configuration.provider.usesAppleIntelligence {
                Section(L10n.tr("Apple Intelligence 상태")) {
                    HStack(spacing: 8) {
                        Image(
                            systemName: intelligence.appleIntelligenceStatus.isAvailable
                                ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(
                            intelligence.appleIntelligenceStatus.isAvailable
                                ? Color.green : Color.orange)
                        Text(intelligence.appleIntelligenceStatus.localizedDescription)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !intelligence.appleIntelligenceStatus.isAvailable {
                        HStack(spacing: 8) {
                            if intelligence.appleIntelligenceStatus == .notEnabled {
                                Button(L10n.tr("시스템 설정 열기")) {
                                    if let url = URL(
                                        string:
                                            "x-apple.systempreferences:com.apple.Siri-Settings.extension"
                                    ) {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .controlSize(.small)
                            }
                            Button(L10n.tr("다시 확인")) {
                                intelligence.refreshAppleIntelligenceStatus()
                            }
                            .controlSize(.small)
                        }
                    }

                    Text(L10n.tr("ai.appleIntelligence.chunkHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .onAppear { intelligence.refreshAppleIntelligenceStatus() }
            }

            if intelligence.configuration.provider.usesHeadlessCLI {
                Section(L10n.tr("명령어")) {
                    TextField(
                        "claude",
                        text: $intelligence.configuration.cliCommand,
                        prompt: Text("claude"))
                    switch intelligence.cliStatus {
                    case .unchecked:
                        Text(L10n.tr("확인 중…"))
                            .foregroundStyle(.secondary)
                    case .found(let path):
                        Label(L10n.tr("사용 가능: %@", path), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.green)
                    case .missing:
                        Text(L10n.tr("ai.cli.missing"))
                        .textSelection(.enabled)
                    }
                    Text(L10n.tr("ai.cli.hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .onAppear { intelligence.refreshCLIStatus() }
                .onChange(of: intelligence.configuration.cliCommand) { _, _ in
                    intelligence.refreshCLIStatus()
                }
            }

            if intelligence.configuration.provider.requiresAPIKey
                || intelligence.configuration.provider == .custom
            {
                Section(L10n.tr("API 키")) {
                    HStack {
                        SecureField(
                            intelligence.hasAPIKey
                                ? L10n.tr("저장됨 — 바꾸려면 새 키 입력") : L10n.tr("API 키"),
                            text: $keyDraft)
                        Button(L10n.tr("저장")) {
                            intelligence.saveAPIKey(keyDraft)
                            keyDraft = ""
                        }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if intelligence.hasAPIKey {
                        Button(L10n.tr("저장된 키 삭제"), role: .destructive) {
                            intelligence.removeAPIKey()
                            keyDraft = ""
                        }
                        .controlSize(.small)
                    }
                    Text(L10n.tr("키는 macOS 키체인에 저장되며 이 Mac에서만 사용됩니다."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !intelligence.configuration.provider.usesAppleIntelligence {
                Section(L10n.tr("고급")) {
                    if intelligence.configuration.provider == .anthropic {
                        Toggle(
                            L10n.tr("확장 사고 사용"),
                            isOn: $intelligence.configuration.adaptiveThinking)
                        Text(L10n.tr("Claude 4.6 이전 모델을 쓴다면 꺼야 합니다."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Stepper(
                        L10n.tr("최대 응답 길이: %d 토큰", intelligence.configuration.maxOutputTokens),
                        value: $intelligence.configuration.maxOutputTokens,
                        in: 512...32768, step: 1024)
                }
            }
        }
        .formStyle(.grouped)
        // The Keychain is shared state; something else may have changed it since this sheet
        // was built.
        .onAppear {
            intelligence.refreshKeyPresence()
            intelligence.refreshAppleIntelligenceStatus()
        }
    }
}

/// Built-in and user-defined prompt library.
struct AIPromptsSettingsView: View {
    @Bindable var intelligence: IntelligenceViewModel
    @State private var editingPrompt: IntelligencePrompt?

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section(L10n.tr("기본 제공")) {
                    ForEach(PromptLibrary.builtIns) { prompt in
                        HStack {
                            Text(prompt.title)
                            Spacer()
                            Button(L10n.tr("복사해서 편집")) {
                                editingPrompt = intelligence.duplicate(prompt)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
                Section(L10n.tr("내 프롬프트")) {
                    if intelligence.customPrompts.isEmpty {
                        Text(L10n.tr("아직 없습니다."))
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    ForEach(intelligence.customPrompts) { prompt in
                        HStack {
                            Text(prompt.title)
                            Spacer()
                            Button(L10n.tr("편집")) { editingPrompt = prompt }
                                .buttonStyle(.link)
                                .font(.caption)
                            Button(role: .destructive) {
                                intelligence.deleteCustomPrompt(withID: prompt.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("프롬프트 삭제"))
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button(L10n.tr("새 프롬프트")) { editingPrompt = intelligence.addCustomPrompt() }
                Spacer()
            }
            .padding(12)
        }
        .sheet(item: $editingPrompt) { prompt in
            PromptEditor(prompt: prompt) { edited in
                intelligence.update(edited)
            }
        }
    }
}

// MARK: - Prompt editor

private struct PromptEditor: View {
    @State var prompt: IntelligencePrompt
    let onSave: (IntelligencePrompt) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L10n.tr("제목"), text: $prompt.title)
                .textFieldStyle(.roundedBorder)

            Text(L10n.tr("역할 (시스템 프롬프트)"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $prompt.system)
                .font(.callout.monospaced())
                .frame(height: 90)
                .border(.quaternary)

            Text(L10n.tr("지시문 — {{transcript}} 자리에 전사가 들어갑니다"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $prompt.template)
                .font(.callout.monospaced())
                .frame(minHeight: 160)
                .border(.quaternary)

            if !prompt.template.contains("{{transcript}}") {
                Label(
                    L10n.tr("{{transcript}}가 없어 전사가 지시문 끝에 덧붙습니다."),
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button(L10n.tr("취소")) { dismiss() }
                Button(L10n.tr("저장")) {
                    onSave(prompt)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(prompt.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 520)
    }
}
