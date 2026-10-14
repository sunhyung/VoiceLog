import AppKit
import SwiftUI
import VoiceLogCore

/// The summarise-and-ask pane beside a transcript.
///
/// Answers stream in rather than appearing at the end. A local model reading an hour-long
/// meeting can take minutes, and a panel that shows nothing until it finishes is
/// indistinguishable from one that has crashed.
struct IntelligencePanel: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    let recording: Recording

    @State private var question = ""
    @State private var isShowingSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if intelligence.isReady {
                content
            } else {
                notConfigured
            }
        }
        .frame(width: 340)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.background.secondary)
        .sheet(isPresented: $isShowingSettings) {
            AISettingsView(intelligence: intelligence)
        }
        // Its own alert rather than routing through the recorder's: a provider that is down or
        // a key that has expired has nothing to do with recording, and the message needs to
        // name the provider to be actionable.
        .alert(
            "AI 요청 실패",
            isPresented: Binding(
                get: { intelligence.errorMessage != nil },
                set: { if !$0 { intelligence.errorMessage = nil } })
        ) {
            Button("확인", role: .cancel) { intelligence.errorMessage = nil }
        } message: {
            Text(intelligence.errorMessage ?? "")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Label("AI", systemImage: "sparkles")
                .font(.headline)
            Spacer(minLength: 0)
            if intelligence.isRunning {
                Button("중지") { intelligence.cancel() }
                    .controlSize(.small)
            }
            Button {
                isShowingSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help("AI 설정")
            .accessibilityLabel("AI 설정")
        }
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private var notConfigured: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AI 제공자가 설정되지 않았습니다.")
                .font(.callout)
            Text(
                "Ollama나 LM Studio를 쓰면 전사 내용이 이 Mac을 벗어나지 않습니다. "
                    + "클라우드 서비스를 쓰려면 API 키가 필요합니다."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Button("설정 열기") { isShowingSettings = true }
                .controlSize(.small)
            Spacer()
        }
        .padding(14)
    }

    // MARK: - Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            promptBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let warning = intelligence.privacyWarning {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let isCurrentRecordingActive = (intelligence.activeRecordingID == recording.id)
                    let progress =
                        isCurrentRecordingActive
                        ? (intelligence.status.isEmpty ? intelligence.translationProgress : intelligence.status)
                        : ""
                    if !progress.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(progress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(recording.translations ?? []) { translation in
                        translationRow(translation)
                    }
                    if isCurrentRecordingActive, !intelligence.streamedText.isEmpty {
                        liveAnswer
                    }
                    ForEach(recording.notes ?? []) { note in
                        savedNote(note)
                    }
                    if (!isCurrentRecordingActive || intelligence.streamedText.isEmpty),
                        (recording.notes ?? []).isEmpty,
                        (recording.translations ?? []).isEmpty,
                        !(isCurrentRecordingActive && intelligence.isRunning)
                    {
                        Text("위에서 프롬프트를 골라 실행하거나, 아래에 질문을 입력하세요.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
            Divider()
            askBar
        }
    }

    private var promptBar: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(intelligence.prompts) { prompt in
                    Button(prompt.title) { run(prompt) }
                }
            } label: {
                Label("프롬프트", systemImage: "wand.and.stars")
            }
            .menuStyle(.borderlessButton)

            Menu {
                ForEach(IntelligenceViewModel.translationTargets, id: \.self) { language in
                    Button {
                        translate(to: language)
                    } label: {
                        // A tick marks languages already done, so re-running is a deliberate
                        // choice rather than an accidental second bill.
                        if recording.translation(for: language) != nil {
                            Label(
                                IntelligenceViewModel.languageName(language),
                                systemImage: "checkmark")
                        } else {
                            Text(IntelligenceViewModel.languageName(language))
                        }
                    }
                }
            } label: {
                Label("번역", systemImage: "character.bubble")
            }
            .menuStyle(.borderlessButton)
        }
        .disabled(intelligence.isRunning || recording.segments.isEmpty)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// Finished translations, with the coverage figure kept visible.
    ///
    /// A translation that only reached 80% of the transcript still exports as a
    /// complete-looking subtitle file, with the missing lines silently in the original
    /// language. Showing the number is the only way the user finds out before sending it on.
    private func translationRow(_ translation: TranslatedTranscript) -> some View {
        let coverage = translation.coverage(of: recording.segments)
        return HStack(spacing: 6) {
            Image(systemName: "character.bubble")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(translation.displayName)
                .font(.callout)
            if coverage < 1 {
                Text("\(Int(coverage * 100))%")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("일부 구간이 번역되지 않아 원문 그대로 남아 있습니다.")
            }
            Spacer(minLength: 0)
            Button(role: .destructive) {
                Task {
                    await model.deleteTranslation(
                        for: translation.languageIdentifier, from: recording)
                }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("번역 삭제")
            .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 8))
    }

    /// The answer as it arrives. Unsaved until the run finishes — a half-written summary is
    /// not worth persisting, and saving it would clutter the list with fragments.
    private var liveAnswer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(intelligence.runningPromptTitle)
                    .font(.caption.weight(.semibold))
                if intelligence.isRunning {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
                if !intelligence.isRunning {
                    Button("지우기") { intelligence.clearOutput() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            Text(intelligence.streamedText)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
    }

    private func savedNote(_ note: IntelligenceNote) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(note.promptTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(note.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Menu {
                    Button("복사") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(note.text, forType: .string)
                    }
                    Button("삭제", role: .destructive) {
                        Task { await model.deleteNote(withID: note.id, from: recording) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("노트 작업")
            }
            Text(note.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            // The model is recorded because answers are not reproducible across models, and it
            // is the first thing worth knowing when one looks wrong.
            Text(note.model)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 8))
    }

    private var askBar: some View {
        HStack(spacing: 8) {
            TextField("이 회의에 대해 질문하기", text: $question, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .onSubmit(ask)
            Button {
                ask()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("질문 보내기")
            .disabled(
                intelligence.isRunning
                    || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(14)
    }

    // MARK: - Actions

    private func run(_ prompt: IntelligencePrompt) {
        Task {
            if let note = await intelligence.run(prompt, on: recording) {
                await model.addNote(note, to: recording)
                intelligence.clearOutput()
            }
        }
    }

    private func translate(to language: String) {
        Task {
            if let translation = await intelligence.translate(recording, to: language) {
                await model.addTranslation(translation, to: recording)
            }
        }
    }

    private func ask() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !intelligence.isRunning else { return }
        question = ""
        Task {
            var prompt = PromptLibrary.chat
            // The saved note is titled with the question so a list of answers stays readable
            // without opening each one.
            prompt.title = trimmed
            if let note = await intelligence.run(prompt, on: recording, question: trimmed) {
                await model.addNote(note, to: recording)
                intelligence.clearOutput()
            }
        }
    }
}
