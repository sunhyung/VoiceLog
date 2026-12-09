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
    /// Resizable panel width supplied by `TranscriptView`.
    var width: CGFloat = 340
    /// Currently displayed translation language in the transcript pane, if any.
    var activeTranslationID: String? = nil
    /// Invoked when the user clicks a `[mm:ss]` timestamp citation inside an AI note.
    var onSeekToTimestamp: ((TimeInterval) -> Void)? = nil
    /// Invoked when the user selects a completed translation to view inline in the transcript.
    var onSelectTranslation: ((String?) -> Void)? = nil
    /// Routes transient completion notices to the window's unified floating toast.
    var onToast: ((String) -> Void)? = nil

    private enum PanelTab: String, CaseIterable, Identifiable {
        case ai
        case memo
        var id: String { rawValue }
    }

    @State private var activeTab: PanelTab = .ai
    @State private var memoDraft = ""
    @State private var memoSaveTask: Task<Void, Never>?
    @State private var isSavingMemo = false
    @State private var question = ""
    @State private var isShowingSettings = false
    @State private var copiedNoteID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            tabStrip
            Divider()
            switch activeTab {
            case .ai:
                if intelligence.isReady {
                    content
                } else {
                    notConfigured
                }
            case .memo:
                memoTabContent
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.background.secondary)
        .onAppear {
            memoDraft = recording.userMemo ?? ""
        }
        .onChange(of: recording.id) { _, _ in
            memoSaveTask?.cancel()
            memoSaveTask = nil
            memoDraft = recording.userMemo ?? ""
        }
        .onChange(of: recording.userMemo) { _, newValue in
            let incoming = newValue ?? ""
            if memoSaveTask == nil && incoming != memoDraft {
                memoDraft = incoming
            }
        }
        .onDisappear {
            flushMemoIfNeeded()
        }
        .sheet(isPresented: $isShowingSettings) {
            AISettingsView(intelligence: intelligence)
        }
        // Its own alert rather than routing through the recorder's: a provider that is down or
        // a key that has expired has nothing to do with recording, and the message needs to
        // name the provider to be actionable.
        .alert(
            L10n.tr("AI 요청 실패"),
            isPresented: Binding(
                get: { intelligence.errorMessage != nil },
                set: { if !$0 { intelligence.errorMessage = nil } })
        ) {
            Button(L10n.tr("확인"), role: .cancel) { intelligence.errorMessage = nil }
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
                Button(L10n.tr("중지")) { intelligence.cancel() }
                    .controlSize(.small)
            }
            Button {
                isShowingSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
            .help(L10n.tr("AI 설정"))
            .accessibilityLabel(L10n.tr("AI 설정"))
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private var tabStrip: some View {
        HStack(spacing: 4) {
            tabButton(.ai, title: L10n.tr("AI 노트"), hasDot: false)
            tabButton(.memo, title: L10n.tr("내 메모"), hasDot: recording.hasUserMemo)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func tabButton(_ tab: PanelTab, title: String, hasDot: Bool) -> some View {
        let selected = activeTab == tab
        return Button {
            activeTab = tab
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .medium))
                if hasDot {
                    Circle()
                        .fill(selected ? Color.white : Color.accentColor)
                        .frame(width: 5, height: 5)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : Color.secondary)
            .background(
                selected
                    ? AnyShapeStyle(Color.accentColor)
                    : AnyShapeStyle(.quaternary.opacity(0.35)),
                in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Scratchpad Memo Tab (Granola-Style)

    private var memoTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("memo.panel.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ZStack(alignment: .topLeading) {
                if memoDraft.isEmpty {
                    Text(L10n.tr("memo.panel.placeholder"))
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 9)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $memoDraft)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .onChange(of: memoDraft) { _, newValue in
                        scheduleMemoSave(newValue)
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 8) {
                Button {
                    enhanceMyNotes()
                } label: {
                    Label(L10n.tr("내 메모 확장하기"), systemImage: "sparkles")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    memoDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || recording.segments.isEmpty
                        || !intelligence.isReady
                        || intelligence.isRunning)

                HStack {
                    if isSavingMemo {
                        Text(L10n.tr("저장 중…"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else if !memoDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(L10n.tr("자동 저장됨"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    if !intelligence.isReady {
                        Button(L10n.tr("AI 설정")) { isShowingSettings = true }
                            .buttonStyle(.link)
                            .font(.caption2)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func scheduleMemoSave(_ text: String) {
        memoSaveTask?.cancel()
        isSavingMemo = true
        let targetRecording = recording
        memoSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await model.updateUserMemo(text, for: targetRecording)
            isSavingMemo = false
            memoSaveTask = nil
        }
    }

    private func flushMemoIfNeeded() {
        memoSaveTask?.cancel()
        memoSaveTask = nil
        isSavingMemo = false
        let current = memoDraft
        let target = recording
        if current != (target.userMemo ?? "") {
            Task { await model.updateUserMemo(current, for: target) }
        }
    }

    private func enhanceMyNotes() {
        let draft = memoDraft
        let target = recording.updatingUserMemo(draft)
        guard target.hasUserMemo, !target.segments.isEmpty, !intelligence.isRunning else { return }
        memoSaveTask?.cancel()
        memoSaveTask = nil
        isSavingMemo = false
        activeTab = .ai
        Task {
            await model.updateUserMemo(draft, for: recording)
            if let note = await intelligence.enhanceNotes(on: target) {
                await model.addNote(note, to: target)
                intelligence.clearOutput()
            }
        }
    }

    private var notConfigured: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("AI 제공자가 설정되지 않았습니다."))
                .font(.callout)
            Text(L10n.tr("ai.notConfigured.body"))
            .font(.caption)
            .foregroundStyle(.secondary)
            Button(L10n.tr("설정 열기")) { isShowingSettings = true }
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
                    if recording.hasUserMemo, !recording.segments.isEmpty,
                        !(recording.notes ?? []).contains(where: {
                            $0.promptTitle == PromptLibrary.enhanceNotes.title
                        }),
                        !(isCurrentRecordingActive && intelligence.isRunning)
                    {
                        enhanceMemoBanner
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
                        quickStartChips
                    }
                }
                .padding(14)
            }
            Divider()
            askBar
        }
    }

    private var promptBar: some View {
        let recommended = PromptLibrary.recommendedPrompts(
            for: recording, available: intelligence.prompts)
        return HStack(spacing: 10) {
            Menu {
                if recording.hasUserMemo {
                    Button {
                        enhanceMyNotes()
                    } label: {
                        Label(PromptLibrary.enhanceNotes.title, systemImage: "sparkles")
                    }
                    Divider()
                }
                if !recommended.isEmpty {
                    Section(L10n.tr("이 회의에 추천")) {
                        ForEach(recommended) { prompt in
                            Button(prompt.title) { run(prompt) }
                        }
                    }
                }
                Section(L10n.tr("전체 프롬프트")) {
                    ForEach(intelligence.prompts) { prompt in
                        Button(prompt.title) { run(prompt) }
                    }
                }
                Divider()
                Button {
                    generateChapters()
                } label: {
                    Label(L10n.tr("챕터 목차 생성"), systemImage: "list.bullet.indent")
                }
                Button {
                    extractActionItems()
                } label: {
                    Label(L10n.tr("액션 아이템 추출"), systemImage: "checklist.checked")
                }
            } label: {
                Label(L10n.tr("프롬프트"), systemImage: "wand.and.stars")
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
                Label(L10n.tr("번역"), systemImage: "character.bubble")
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
        let isViewing = activeTranslationID == translation.languageIdentifier
        return HStack(spacing: 6) {
            Image(systemName: "character.bubble")
                .foregroundStyle(isViewing ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            Text(translation.displayName)
                .font(.callout.weight(isViewing ? .semibold : .regular))
            if coverage < 1 {
                Text("\(Int(coverage * 100))%")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(L10n.tr("일부 구간이 번역되지 않아 원문 그대로 남아 있습니다."))
            }
            Spacer(minLength: 0)
            if let onSelectTranslation {
                Button(isViewing ? L10n.tr("translation.view.original") : L10n.tr("translation.view.show")) {
                    onSelectTranslation(isViewing ? nil : translation.languageIdentifier)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            Button(role: .destructive) {
                if isViewing {
                    onSelectTranslation?(nil)
                }
                Task {
                    await model.deleteTranslation(
                        for: translation.languageIdentifier, from: recording)
                }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("번역 삭제"))
            .font(.caption)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isViewing
                ? AnyShapeStyle(Color.accentColor.opacity(0.12))
                : AnyShapeStyle(.quaternary.opacity(0.25)),
            in: .rect(cornerRadius: 8))
    }

    private var enhanceMemoBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "note.text.badge.plus")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr("작성한 메모가 있습니다"))
                    .font(.caption.weight(.semibold))
                Spacer()
                Button(L10n.tr("편집")) { activeTab = .memo }
                    .buttonStyle(.link)
                    .font(.caption2)
            }
            Text(
                recording.trimmedUserMemo
                    .replacingOccurrences(of: "\n", with: " ")
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)

            Button {
                enhanceMyNotes()
            } label: {
                Label(L10n.tr("내 메모 확장하기"), systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(intelligence.isRunning)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private var quickStartChips: some View {
        let recommended = PromptLibrary.recommendedPrompts(
            for: recording, available: intelligence.prompts)
        let recommendedIDs = Set(recommended.map(\.id))
        let baseQuick = intelligence.prompts.filter { !recommendedIDs.contains($0.id) }.prefix(
            max(0, 4 - recommended.count))
        let orderedQuick = recommended + Array(baseQuick)

        return VStack(alignment: .leading, spacing: 8) {
            Text(
                recording.segments.isEmpty
                    ? L10n.tr("전사된 내용이 있어야 AI를 실행할 수 있습니다.") : L10n.tr("빠른 실행")
            )
                .font(.caption)
                .foregroundStyle(.secondary)

            if !recording.segments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(orderedQuick) { prompt in
                        quickPromptButton(prompt, isRecommended: recommendedIDs.contains(prompt.id))
                    }
                    if recording.chapterList.isEmpty {
                        Button {
                            generateChapters()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "list.bullet.indent")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                Text(L10n.tr("챕터 목차 생성"))
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(intelligence.isRunning)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quickPromptButton(_ prompt: IntelligencePrompt, isRecommended: Bool) -> some View {
        Button {
            run(prompt)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(prompt.title)
                    .font(.callout)
                    .foregroundStyle(.primary)
                if isRecommended {
                    Text(L10n.tr("추천"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.14), in: .capsule)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(intelligence.isRunning)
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
                    Button(L10n.tr("지우기")) { intelligence.clearOutput() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            MarkdownNoteView(
                text: intelligence.streamedText, onSeekToTimestamp: onSeekToTimestamp)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
    }

    private func savedNote(_ note: IntelligenceNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(note.promptTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(note.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 0)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(note.text, forType: .string)
                    copiedNoteID = note.id
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        if copiedNoteID == note.id { copiedNoteID = nil }
                    }
                } label: {
                    Image(systemName: copiedNoteID == note.id ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(copiedNoteID == note.id ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("복사"))
                .accessibilityLabel(L10n.tr("노트 복사"))

                Menu {
                    Button(L10n.tr("복사")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(note.text, forType: .string)
                    }
                    Button(L10n.tr("삭제"), role: .destructive) {
                        Task { await model.deleteNote(withID: note.id, from: recording) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L10n.tr("노트 작업"))
            }
            MarkdownNoteView(text: note.text, onSeekToTimestamp: onSeekToTimestamp)
            // The model is recorded because answers are not reproducible across models, and it
            // is the first thing worth knowing when one looks wrong.
            Text(note.model)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: .rect(cornerRadius: 8))
    }

    private var askBar: some View {
        HStack(spacing: 8) {
            TextField(L10n.tr("이 회의에 대해 질문하기"), text: $question, axis: .vertical)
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
            .accessibilityLabel(L10n.tr("질문 보내기"))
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

    private func generateChapters() {
        Task {
            if let chapters = await intelligence.generateChapters(for: recording) {
                await model.updateChapters(chapters, for: recording)
            }
        }
    }

    private func extractActionItems() {
        Task {
            if let items = await intelligence.extractActionItems(for: recording) {
                let added = await model.mergeActionItems(items, into: recording)
                let msg =
                    added > 0
                    ? L10n.tr("actions.extractAI.added", added)
                    : L10n.tr("actions.harvest.none")
                onToast?(msg)
            }
        }
    }

    private func translate(to language: String) {
        Task {
            if let translation = await intelligence.translate(recording, to: language) {
                await model.addTranslation(translation, to: recording)
                onSelectTranslation?(translation.languageIdentifier)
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

// MARK: - Lightweight Markdown Renderer

/// Renders LLM-generated Markdown notes (headings, bullet/numbered lists, inline emphasis/code)
/// without pulling in a web view or third-party parser.
struct MarkdownNoteView: View {
    let text: String
    var onSeekToTimestamp: ((TimeInterval) -> Void)? = nil

    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case checkbox(id: Int, checked: Bool, text: String)
        case bullet(id: Int, marker: String, text: String)
        case quote(id: Int, text: String)
        case codeBlock(id: Int, code: String)
        case divider(id: Int)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                .checkbox(let id, _, _),
                .bullet(let id, _, _),
                .quote(let id, _),
                .codeBlock(let id, _),
                .divider(let id),
                .paragraph(let id, _):
                return id
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(parsedBlocks) { block in
                switch block {
                case .heading(let id, let level, let content):
                    inlineText(content)
                        .font(headingFont(for: level))
                        .padding(.top, id == 0 ? 0 : (level <= 2 ? 8 : 5))
                        .fixedSize(horizontal: false, vertical: true)
                case .checkbox(_, let checked, let content):
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.callout)
                            .foregroundStyle(checked ? Color.green : Color.secondary)
                            .padding(.top, 1)
                        inlineText(content)
                            .font(.callout)
                            .strikethrough(checked)
                            .foregroundStyle(checked ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 2)
                case .bullet(_, let marker, let content):
                    HStack(alignment: .top, spacing: 6) {
                        Text(marker)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        inlineText(content)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 4)
                case .quote(_, let content):
                    HStack(alignment: .top, spacing: 8) {
                        Capsule()
                            .fill(Color.accentColor.opacity(0.55))
                            .frame(width: 3)
                        inlineText(content)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 3)
                case .codeBlock(_, let code):
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(code)
                            .font(.caption.monospaced())
                            .fixedSize(horizontal: true, vertical: false)
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                case .divider:
                    Divider()
                        .padding(.vertical, 3)
                case .paragraph(_, let content):
                    inlineText(content)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(
            \.openURL,
            OpenURLAction { url in
                if let seconds = NoteTimestamps.seconds(from: url), let onSeekToTimestamp {
                    onSeekToTimestamp(seconds)
                    return .handled
                }
                return .systemAction
            })
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .headline
        case 2: return .subheadline.weight(.semibold)
        default: return .callout.weight(.semibold)
        }
    }

    private func inlineText(_ raw: String) -> Text {
        let withURLs = Self.linkifyBareURLs(raw)
        let prepared = onSeekToTimestamp != nil ? NoteTimestamps.linkify(withURLs) : withURLs
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: prepared, options: options) {
            return Text(attributed)
        }
        return Text(raw)
    }

    /// Converts bare `https://...` URLs (such as GitHub's `Full Changelog` compare links) into
    /// clickable Markdown links while leaving existing `[label](url)` links untouched.
    private static func linkifyBareURLs(_ input: String) -> String {
        guard input.contains("http://") || input.contains("https://") else { return input }
        guard let regex = try? NSRegularExpression(pattern: #"(?<!\]\()(?<!<)(https?://[^\s<>)\]]+)"#)
        else {
            return input
        }
        let ns = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }
        var result = input
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            var urlText = String(result[range])
            var trailing = ""
            while let last = urlText.last, ".,;:!?".contains(last) {
                trailing.insert(last, at: trailing.startIndex)
                urlText.removeLast()
            }
            guard !urlText.isEmpty else { continue }
            result.replaceSubrange(range, with: "[\(urlText)](\(urlText))\(trailing)")
        }
        return result
    }

    private var parsedBlocks: [Block] {
        var blocks: [Block] = []
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var nextID = 0
        var inCodeFence = false
        var codeLines: [String] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    blocks.append(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")))
                    nextID += 1
                    codeLines.removeAll()
                    inCodeFence = false
                } else {
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeLines.append(rawLine)
                continue
            }

            guard !trimmed.isEmpty else { continue }
            // Skip standalone HTML comments sometimes present in GitHub release bodies.
            if trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->") { continue }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.divider(id: nextID))
            } else if trimmed.hasPrefix("#### ") {
                blocks.append(.heading(id: nextID, level: 4, text: String(trimmed.dropFirst(5))))
            } else if trimmed.hasPrefix("### ") {
                blocks.append(.heading(id: nextID, level: 3, text: String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                blocks.append(.heading(id: nextID, level: 2, text: String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                blocks.append(.heading(id: nextID, level: 1, text: String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ")
            {
                blocks.append(
                    .checkbox(id: nextID, checked: true, text: String(trimmed.dropFirst(6))))
            } else if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") {
                blocks.append(
                    .checkbox(id: nextID, checked: false, text: String(trimmed.dropFirst(6))))
            } else if trimmed.hasPrefix("> ") {
                blocks.append(.quote(id: nextID, text: String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                blocks.append(.bullet(id: nextID, marker: "•", text: String(trimmed.dropFirst(2))))
            } else if let dotRange = trimmed.range(of: ". "),
                let prefix = Int(trimmed[..<dotRange.lowerBound]), prefix > 0, prefix < 100
            {
                let content = String(trimmed[dotRange.upperBound...])
                blocks.append(.bullet(id: nextID, marker: "\(prefix).", text: content))
            } else {
                blocks.append(.paragraph(id: nextID, text: trimmed))
            }
            nextID += 1
        }

        if inCodeFence && !codeLines.isEmpty {
            blocks.append(.codeBlock(id: nextID, code: codeLines.joined(separator: "\n")))
        }
        return blocks
    }
}
