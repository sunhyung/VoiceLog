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
                    .tabItem { Label("제공자", systemImage: "server.rack") }
                AIPromptsSettingsView(intelligence: intelligence)
                    .tabItem { Label("프롬프트", systemImage: "text.badge.star") }
            }
            .padding(.top, 10)

            if showsDoneButton {
                Divider()
                HStack {
                    Spacer()
                    Button("완료") { dismiss() }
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
                Picker("제공자", selection: $intelligence.configuration.provider) {
                    // Local first, and visibly separated: choosing between "stays on this Mac"
                    // and "goes to someone's server" is the decision that actually matters here.
                    Section("이 Mac에서 실행") {
                        ForEach(LLMProvider.allCases.filter(\.isLocal)) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    Section("클라우드") {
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

                TextField("모델", text: $intelligence.configuration.model)
                if !intelligence.configuration.provider.usesHeadlessCLI {
                    TextField(
                        "엔드포인트 (비우면 기본값)",
                        text: $intelligence.configuration.baseURLOverride,
                        prompt: Text(intelligence.configuration.provider.defaultBaseURL))
                }
            }

            if intelligence.configuration.provider.usesHeadlessCLI {
                Section("명령어") {
                    TextField(
                        "claude",
                        text: $intelligence.configuration.cliCommand,
                        prompt: Text("claude"))
                    switch intelligence.cliStatus {
                    case .unchecked:
                        Text("확인 중…")
                            .foregroundStyle(.secondary)
                    case .found(let path):
                        Label("사용 가능: \(path)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.green)
                    case .missing:
                        Text(
                            "찾을 수 없습니다. Claude Code를 설치하거나 절대 경로를 입력하세요: "
                                + "npm install -g @anthropic-ai/claude-code"
                        )
                        .textSelection(.enabled)
                    }
                    Text(
                        "인증은 claude 로그인 그대로 사용하므로 API 키가 필요 없습니다. "
                            + "모델을 비우면 claude 기본 모델로 실행됩니다."
                    )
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
                Section("API 키") {
                    HStack {
                        SecureField(
                            intelligence.hasAPIKey ? "저장됨 — 바꾸려면 새 키 입력" : "API 키",
                            text: $keyDraft)
                        Button("저장") {
                            intelligence.saveAPIKey(keyDraft)
                            keyDraft = ""
                        }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if intelligence.hasAPIKey {
                        Button("저장된 키 삭제", role: .destructive) {
                            intelligence.removeAPIKey()
                            keyDraft = ""
                        }
                        .controlSize(.small)
                    }
                    Text("키는 macOS 키체인에 저장되며 이 Mac에서만 사용됩니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("고급") {
                if intelligence.configuration.provider == .anthropic {
                    Toggle("확장 사고 사용", isOn: $intelligence.configuration.adaptiveThinking)
                    Text("Claude 4.6 이전 모델을 쓴다면 꺼야 합니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Stepper(
                    "최대 응답 길이: \(intelligence.configuration.maxOutputTokens) 토큰",
                    value: $intelligence.configuration.maxOutputTokens,
                    in: 512...32768, step: 1024)
            }
        }
        .formStyle(.grouped)
        // The Keychain is shared state; something else may have changed it since this sheet
        // was built.
        .onAppear { intelligence.refreshKeyPresence() }
    }
}

/// Built-in and user-defined prompt library.
struct AIPromptsSettingsView: View {
    @Bindable var intelligence: IntelligenceViewModel
    @State private var editingPrompt: IntelligencePrompt?

    var body: some View {
        VStack(spacing: 0) {
            List {
                Section("기본 제공") {
                    ForEach(PromptLibrary.builtIns) { prompt in
                        HStack {
                            Text(prompt.title)
                            Spacer()
                            Button("복사해서 편집") {
                                editingPrompt = intelligence.duplicate(prompt)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
                Section("내 프롬프트") {
                    if intelligence.customPrompts.isEmpty {
                        Text("아직 없습니다.")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                    ForEach(intelligence.customPrompts) { prompt in
                        HStack {
                            Text(prompt.title)
                            Spacer()
                            Button("편집") { editingPrompt = prompt }
                                .buttonStyle(.link)
                                .font(.caption)
                            Button(role: .destructive) {
                                intelligence.deleteCustomPrompt(withID: prompt.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("프롬프트 삭제")
                        }
                    }
                }
            }
            Divider()
            HStack {
                Button("새 프롬프트") { editingPrompt = intelligence.addCustomPrompt() }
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
            TextField("제목", text: $prompt.title)
                .textFieldStyle(.roundedBorder)

            Text("역할 (시스템 프롬프트)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $prompt.system)
                .font(.callout.monospaced())
                .frame(height: 90)
                .border(.quaternary)

            Text("지시문 — {{transcript}} 자리에 전사가 들어갑니다")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $prompt.template)
                .font(.callout.monospaced())
                .frame(minHeight: 160)
                .border(.quaternary)

            if !prompt.template.contains("{{transcript}}") {
                Label(
                    "{{transcript}}가 없어 전사가 지시문 끝에 덧붙습니다.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("취소") { dismiss() }
                Button("저장") {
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
