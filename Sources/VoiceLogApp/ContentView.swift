import SwiftUI
import VoiceLogCore

struct ContentView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    @Bindable var dictation: DictationController

    @State private var isDropTargeted = false
    /// Sidebar and sheet state. Owned per-window here and read by the menu bar through
    /// `focusedSceneValue`, so each window keeps its own.
    @State private var windowState = WindowState()

    var body: some View {
        NavigationSplitView(columnVisibility: $windowState.columnVisibility) {
            SidebarView(model: model, dictation: dictation, windowState: windowState)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
                // SwiftUI's own sidebar button crashed the app every time the sidebar was
                // reopened. Pressing it re-vends the toolbar from inside the window's layout
                // pass, and the constraint invalidation that follows is one AppKit refuses
                // mid-layout. Assigning `columnVisibility` reaches the same end without going
                // through the toolbar, so the built-in control is replaced by one that does that.
                .toolbar(removing: .sidebarToggle)
        } detail: {
            LibraryView(model: model, intelligence: intelligence, windowState: windowState)
        }
        // Dropping a file anywhere on the window imports it — the gesture people reach for
        // first with a transcription app.
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.phase.isBusy, !urls.isEmpty else { return false }
            Task { await model.importFiles(at: urls) }
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .alert(
            "오류",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("확인", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $windowState.isShowingURLPrompt) {
            urlPrompt
        }
        // Confirmed rather than done outright: the existing transcript is replaced, and any
        // corrections typed into it or speaker names given to it go with it. Presented here
        // rather than in `TranscriptView` so the Record menu and the toolbar share one
        // confirm and neither path can skip it.
        .confirmationDialog(
            "전사문을 다시 만들까요?",
            isPresented: $windowState.isConfirmingReprocess,
            titleVisibility: .visible
        ) {
            Button("다시 처리", role: .destructive) {
                guard let recording = model.selectedRecording else { return }
                Task { await model.reprocess(recording) }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text(reprocessMessage)
        }
        .focusedSceneValue(\.windowState, windowState)
        .toolbar { sidebarToggle }
    }

    /// The link-import sheet. Lives here rather than in the sidebar so it can open even
    /// while the sidebar is hidden — the menu sets the same flag.
    private var urlPrompt: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("영상 링크에서 가져오기")
                .font(.headline)
            TextField("https://…", text: $windowState.urlDraft)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 380)
                .onSubmit(startURLImport)
            Text("YouTube를 비롯해 yt-dlp이 지원하는 사이트의 오디오를 받아 전사합니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("취소") { windowState.isShowingURLPrompt = false }
                Button("가져오기", action: startURLImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!YouTubeImporter.isSupportedURL(windowState.urlDraft))
            }
        }
        .padding(18)
    }

    private func startURLImport() {
        let url = windowState.urlDraft
        guard YouTubeImporter.isSupportedURL(url) else { return }
        windowState.isShowingURLPrompt = false
        Task { await model.importFromURL(url) }
    }

    /// Whisper caveat only: Apple's recogniser reproduced the same text on a repeat of the
    /// excerpt that varied for Whisper (see ``WhisperTranscriber``), so claiming this of any
    /// other engine would be inventing a caveat.
    private var reprocessMessage: String {
        """
        현재 설정(\(model.transcriptionEngine.displayName), \
        \(model.expectedSpeakers > 0 ? "참석자 \(model.expectedSpeakers)명" : "참석자 자동"))으로 \
        전사와 화자 분리를 다시 실행합니다.

        지금 전사문과 참석자 이름은 새 결과로 대체되며, 직접 고친 내용도 사라집니다. \
        녹음 파일과 AI 노트·번역은 그대로 남습니다.\
        \(model.transcriptionEngine == .whisperLargeV3 ? "\n\n같은 설정으로 다시 실행해도 전사문이 조금 달라질 수 있습니다." : "")
        """
    }

    /// Stands in for the sidebar button SwiftUI would have supplied.
    ///
    /// It looks the same and sits in the same place, but it moves the sidebar by assigning
    /// `columnVisibility` instead of going through `NavigationSplitView`'s own toggle — the path
    /// that raised inside AppKit's layout pass and took the whole app down.
    private var sidebarToggle: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                windowState.toggleSidebar()
            } label: {
                Label("사이드바", systemImage: "sidebar.leading")
            }
            .help(windowState.isSidebarVisible ? "사이드바 숨기기" : "사이드바 보기")
            // The ⌃⌘S shortcut lives on the View menu item in `AppCommands`, which is what
            // advertises it. Declaring it here too would register the same key twice.
        }
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var dictation: DictationController
    @Bindable var windowState: WindowState

    var body: some View {
        // Controls only. The library used to live under this panel and got squeezed to a
        // few rows in a short window; it now has the whole detail area in `LibraryView`.
        ScrollView(.vertical) {
            RecorderPanel(model: model, dictation: dictation, windowState: windowState)
        }
    }
}

// MARK: - Library

/// The recordings library: one chronological list, newest first.
///
/// Lives in the wide detail area rather than the sidebar, where a meeting library can show
/// dates and durations without squeezing the record button off-screen. Tapping a row pushes
/// the transcript; the navigation path *is* `selectedRecordingID`, so recording, importing,
/// deleting and the Record menu keep working unchanged — finishing a recording selects it,
/// which opens it, and deleting the open one pops back here.
private struct LibraryView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    @Bindable var windowState: WindowState

    @State private var renaming: Recording?

    /// Newest first. `store.list()` makes no order promise, and `filteredRecordings`
    /// preserves it, so the sort happens here where the chronological contract lives.
    private var ordered: [Recording] {
        model.filteredRecordings.sorted { $0.createdAt > $1.createdAt }
    }

    private var path: Binding<[Recording.ID]> {
        Binding(
            get: { model.selectedRecordingID.map { [$0] } ?? [] },
            set: { model.selectedRecordingID = $0.last })
    }

    var body: some View {
        NavigationStack(path: path) {
            Group {
                if model.filteredRecordings.isEmpty {
                    ContentUnavailableView(
                        model.searchQuery.isEmpty ? "저장된 녹음이 없습니다." : "검색 결과가 없습니다.",
                        systemImage: model.searchQuery.isEmpty ? "waveform" : "magnifyingglass",
                        description: Text(
                            model.searchQuery.isEmpty
                                ? "왼쪽에서 새로 녹음을 시작하거나 파일을 가져오세요."
                                : "‘\(model.searchQuery)’에 해당하는 녹음이 없습니다."))
                } else {
                    List(ordered) { recording in
                        NavigationLink(value: recording.id) {
                            RecordingRow(recording: recording)
                        }
                        .contextMenu {
                            Button("이름 바꾸기") {
                                renaming = recording
                            }
                            Divider()
                            Button("삭제", role: .destructive) {
                                Task { await model.delete(recording) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("녹음")
            .navigationSubtitle("\(model.filteredRecordings.count)개")
            .searchable(
                text: $model.searchQuery,
                prompt: "제목·참석자·전사 내용 검색")
            .navigationDestination(for: Recording.ID.self) { id in
                if let recording = model.recordings.first(where: { $0.id == id }) {
                    TranscriptView(
                        model: model, intelligence: intelligence, recording: recording,
                        windowState: windowState
                    )
                    // The window title follows the open recording: with a unified toolbar
                    // this is what names the window.
                    .navigationTitle(recording.title)
                    .navigationSubtitle(
                        Text(
                            recording.createdAt,
                            format: .dateTime.year().month().day().hour().minute()))
                } else {
                    ContentUnavailableView(
                        "녹음을 찾을 수 없습니다",
                        systemImage: "exclamationmark.triangle",
                        description: Text("목록으로 돌아가 다시 선택하세요."))
                }
            }
            .sheet(item: $renaming) { recording in
                RenameSheet(model: model, recording: recording)
            }
        }
    }
}

private struct RecordingRow: View {
    let recording: Recording

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(recording.title)
                .font(.headline)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(recording.createdAt, format: .dateTime.month().day().weekday().hour().minute())
                Text("·")
                Text(durationText)
                    .monospacedDigit()
                if !recording.speakers.isEmpty {
                    Text("· 참석자 \(recording.speakers.count)명")
                } else if recording.segments.isEmpty {
                    Text("· 전사 없음")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        // One stop per row under VoiceOver instead of several: Mac navigation moves by
        // container, and a list of thirty recordings is thirty stops, not ninety.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let date = recording.createdAt.formatted(.dateTime.month().day().weekday().hour().minute())
        var parts = [recording.title, date, durationText]
        if !recording.speakers.isEmpty {
            parts.append("참석자 \(recording.speakers.count)명")
        } else if recording.segments.isEmpty {
            parts.append("전사 없음")
        }
        return parts.joined(separator: ", ")
    }

    private var durationText: String {
        let total = Int(recording.duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Renames a recording from the sidebar's context menu.
///
/// A sheet rather than selecting-and-scrolling-to the detail header's title field: the list
/// is where the tidying impulse strikes, and it should finish there too. The save rule
/// matches the header — trimmed, and empty means "keep what was there".
private struct RenameSheet: View {
    @Bindable var model: RecorderViewModel
    let recording: Recording

    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @FocusState private var isDraftFocused: Bool

    init(model: RecorderViewModel, recording: Recording) {
        self.model = model
        self.recording = recording
        _draft = State(initialValue: recording.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("녹음 이름 바꾸기")
                .font(.headline)
            TextField("제목", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 320)
                .focused($isDraftFocused)
                .onSubmit(save)
            HStack {
                Spacer()
                Button("취소") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("저장", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                == recording.title)
            }
        }
        .padding(18)
        .onAppear { isDraftFocused = true }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != recording.title else {
            dismiss()
            return
        }
        let recording = recording
        dismiss()
        Task { await model.rename(recording, to: trimmed) }
    }
}

// MARK: - Vocabulary

/// Edits the glossary of names and jargon the recognisers are biased toward.
///
/// Edits apply as they are made rather than on a Save button. The list is the setting — there is
/// no half-finished state worth protecting, and a sheet that discards a name because it was
/// dismissed the wrong way is a worse outcome than one that keeps it.
private struct VocabularySheet: View {
    @Binding var vocabulary: Vocabulary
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
                Text("사용자 사전")
                    .font(.headline)
                Spacer()
                Picker("사전 구분", selection: $selectedTab) {
                    ForEach(SheetTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
            }

            if selectedTab == .terms {
                Text(
                    "회의에 나오는 사람 이름, 제품명, 사내 용어를 등록하세요. 전사할 때 이 낱말들을 우선해서 알아듣습니다."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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
                        .frame(maxWidth: .infinity, minHeight: 160)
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
                    .frame(minHeight: 160)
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
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(
                    "자주 오인식되는 발음과 올바른 표기를 지정하세요. 전사 후 해당 패턴을 100% 치환합니다 (예: 기톱 ➔ GitHub)."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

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
                                || replacementDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }

                if vocabulary.replacements.isEmpty {
                    Text("아직 등록된 치환 규칙이 없습니다.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 160)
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
                    .frame(minHeight: 160)
                }
            }

            HStack {
                Spacer()
                Button("완료") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 460)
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

// MARK: - Recorder controls

private struct RecorderPanel: View {
    @Bindable var model: RecorderViewModel
    @Bindable var dictation: DictationController
    /// Shared with the menu bar: "링크에서 가져오기…" opens the ContentView-level sheet
    /// through this same state.
    @Bindable var windowState: WindowState

    @State private var isEditingVocabulary = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                recordButton
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.headline)
                        .monospacedDigit()
                    Text(statusDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            modelStatusView

            if let fraction = progressFraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            }

            liveCaptionView

            importButton

            urlImportButton

            watchFolderControl

            settings
        }
        .padding(14)
        .sheet(isPresented: $isEditingVocabulary) {
            VocabularySheet(vocabulary: $model.vocabulary)
        }
    }

    /// Opening files is the other half of a transcription app: most audio worth transcribing
    /// was recorded somewhere else.
    private var importButton: some View {
        Button {
            let urls = MediaImportPanel.chooseFiles()
            guard !urls.isEmpty else { return }
            Task { await model.importFiles(at: urls) }
        } label: {
            Label("오디오·비디오 파일 가져오기", systemImage: "square.and.arrow.down")
                .frame(maxWidth: .infinity)
        }
        .controlSize(.small)
        .disabled(model.phase.isBusy)
    }

    /// Turns system-wide dictation on, and says what it needs.
    ///
    /// The permission state is spelled out rather than left to fail at the moment of use: with
    /// Accessibility withheld the hotkey never fires, which from the user's side is
    /// indistinguishable from the feature being broken.
    @ViewBuilder
    private var dictationControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("어디서나 받아쓰기 (F5)", isOn: $dictation.isEnabled)

            if dictation.isEnabled {
                Picker("입력 방식", selection: $dictation.settings.insertionMethod) {
                    ForEach(TextInsertionMethod.allCases) { method in
                        Text(method.displayName).tag(method)
                    }
                }
                .pickerStyle(.menu)

                Text(dictation.settings.insertionMethod.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // Shown only for the methods that actually depend on it. Asking for control of
                // the whole machine up front, when the selected mode never uses it, is how a
                // permission prompt stops meaning anything.
                if dictation.needsAccessibility {
                    HStack(spacing: 6) {
                        Label("손쉬운 사용 권한 필요", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                        Button("허용하기") { dictation.requestAccessibilityPermission() }
                            .controlSize(.small)
                            .buttonStyle(.link)
                    }
                } else {
                    Text("F5를 눌러 말하고, 다시 눌러 끝내면 변환됩니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if dictation.session.isRunning {
                Label(dictationStatus, systemImage: "waveform.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            }

            if let notice = dictation.clipboardNotice {
                Label(notice, systemImage: "doc.on.clipboard")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var dictationStatus: String {
        switch dictation.session.state {
        case .idle: return ""
        case .recording: return "받아쓰는 중… (F5로 종료)"
        case .transcribing: return "변환 중…"
        case .inserting: return "입력 중…"
        }
    }

    /// What the recogniser is hearing, while recording.
    ///
    /// Shown even before any words arrive, with a placeholder. The point of captions is to tell
    /// the user *now* that the microphone is live and the language is right — appearing only
    /// once the first word lands would leave the anxious first seconds looking identical to a
    /// muted microphone.
    @ViewBuilder
    private var liveCaptionView: some View {
        if model.phase == .recording && model.showsLiveCaptions {
            VStack(alignment: .leading, spacing: 4) {
                Label("실시간 캡션", systemImage: "captions.bubble")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(model.liveCaption.isEmpty ? "듣고 있습니다…" : model.liveCaption)
                    .font(.callout)
                    .foregroundStyle(model.liveCaption.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    // Still updates instantly when Reduce Motion is on: the caption is
                    // information, the fade is decoration.
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.liveCaption)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
        }
    }

    /// Fetches the audio behind a video link.
    ///
    /// Shown even when `yt-dlp` is missing, with the button disabled and the reason stated.
    /// Hiding it instead would leave someone looking for a feature the app advertises with no
    /// way to discover why it is not there.
    @ViewBuilder
    private var urlImportButton: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                windowState.showURLPrompt()
            } label: {
                Label("링크에서 가져오기", systemImage: "link")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .disabled(model.phase.isBusy || !model.isYouTubeToolAvailable)

            if !model.isYouTubeToolAvailable {
                Text("yt-dlp이 설치되어 있지 않습니다. `brew install yt-dlp`")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Picks a folder whose new files get transcribed on their own.
    ///
    /// The status line names the folder rather than just saying "on": a watch folder that is
    /// quietly pointed at the wrong directory looks identical to one that is broken.
    @ViewBuilder
    private var watchFolderControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: model.isWatchingFolder ? "folder.fill.badge.gearshape" : "folder.badge.gearshape")
                    .foregroundStyle(model.isWatchingFolder ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                if let folder = model.watchFolderURL {
                    Text(folder.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                } else {
                    Text("감시 폴더 없음")
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    Button(model.isWatchingFolder ? "폴더 바꾸기…" : "폴더 선택…") {
                        chooseWatchFolder()
                    }
                    if model.isWatchingFolder {
                        Button("감시 중지", role: .destructive) {
                            model.setWatchFolder(nil)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("감시 폴더 설정")
            }
            .font(.callout)

            if model.isWatchingFolder {
                Text(
                    model.isImportingFromWatchFolder
                        ? "새 파일을 가져오는 중…"
                        : "이 폴더에 새로 들어오는 오디오·비디오를 자동으로 전사합니다."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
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

    private var recordButton: some View {
        Button {
            Task {
                switch model.phase {
                case .idle: await model.startRecording()
                case .recording: await model.stopRecording()
                case .importing, .processing: break
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(model.phase == .recording ? Color.red : Color.accentColor)
                    .frame(width: 44, height: 44)
                Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.phase == .recording ? "녹음 중지" : "녹음 시작")
        .disabled(isProcessing)
        .help(model.phase == .recording ? "녹음 중지" : "녹음 시작")
    }

    @ViewBuilder
    private var settings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("회의 유형", selection: $model.meetingMode) {
                ForEach(MeetingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)

            Text(model.meetingMode.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Rendered only once the list is known. A Picker whose selection matches none of
            // its options silently rewrites the binding to the first option — and for the
            // instant before `load()` fills this in, the list is empty, which is exactly that
            // case. That transient used to persist a language the user never chose.
            if model.availableLocales.isEmpty {
                LabeledContent("언어", value: "불러오는 중…")
            } else {
                Picker("언어", selection: $model.localeIdentifier) {
                    ForEach(model.availableLocales, id: \.identifier) { locale in
                        Text(RecorderViewModel.displayName(for: locale))
                            .tag(locale.identifier(.bcp47))
                    }
                }
                .pickerStyle(.menu)
            }

            speakerCountControl

            dictationControl

            Toggle("녹음 중 실시간 캡션", isOn: $model.showsLiveCaptions)
            Text("Apple 음성 인식으로 실시간 표시합니다. 저장되는 전사문은 아래 엔진이 만듭니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("전사 엔진", selection: $model.transcriptionEngine) {
                ForEach(TranscriptionEngine.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .pickerStyle(.menu)

            Text(model.transcriptionEngine.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            vocabularyControl
        }
        .font(.callout)
        .disabled(model.phase.isBusy)
        .toggleStyle(.checkbox)
    }

    /// How many people to expect, so the diarizer does not have to guess.
    ///
    /// Only shown when the mode actually separates speakers. Left on 자동 the diarizer decides,
    /// and on a real 64-minute meeting it decided everyone was the same person — so this is the
    /// difference between a transcript with speakers and one without.
    @ViewBuilder
    private var speakerCountControl: some View {
        if model.meetingMode.diarizesMicrophoneTrack || model.meetingMode.capturesSystemAudio {
            VStack(alignment: .leading, spacing: 4) {
                Picker("참석자 수", selection: $model.expectedSpeakers) {
                    Text("자동").tag(0)
                    ForEach(2...12, id: \.self) { count in
                        Text("\(count)명").tag(count)
                    }
                }
                .pickerStyle(.menu)

                Text(
                    model.expectedSpeakers == 0
                        ? "자동 판정은 참석자를 한 명으로 합치는 경우가 있습니다. 인원을 알면 지정하세요."
                        : "말수가 적은 사람도 포함해 세어 주세요."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Opens the glossary.
    ///
    /// No per-engine caveat here, and that is rather the point of correcting the finished
    /// transcript instead of briefing each recogniser: the terms apply the same way whichever
    /// engine is selected, so there is nothing to warn about.
    @ViewBuilder
    private var vocabularyControl: some View {
        let count = model.vocabulary.phrases.count + model.vocabulary.activeReplacements.count
        VStack(alignment: .leading, spacing: 4) {
            Button {
                isEditingVocabulary = true
            } label: {
                Label(
                    model.vocabulary.isEmpty
                        ? "사용자 사전…" : "사용자 사전 (\(count)개)",
                    systemImage: "character.book.closed"
                )
                .frame(maxWidth: .infinity)
            }
            .controlSize(.small)

            Text("이름·제품명·전문 용어를 등록하면 전사 후 비슷하게 들린 낱말을 바로잡습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// True while the app is busy with something the record button must not interrupt.
    private var isProcessing: Bool {
        switch model.phase {
        case .processing, .importing: return true
        case .idle, .recording: return false
        }
    }

    private var statusTitle: String {
        switch model.phase {
        case .idle: return "대기 중"
        case .recording: return timecode(model.elapsed)
        case .importing: return "파일 가져오는 중…"
        case .processing(let stage, _): return stage.localizedDescription
        }
    }

    private var statusDetail: String {
        switch model.phase {
        case .idle:
            if model.modelsReady {
                return "녹음할 준비가 되었습니다."
            }
            // A failed download used to read as an in-progress one forever, because the
            // error never left the log. The two states get different sentences now.
            if model.modelErrorMessage != nil {
                return "모델 준비에 실패했습니다."
            }
            return "모델을 내려받는 중입니다…"
        case .recording:
            var tracks = ["마이크"]
            if model.capturesSystemAudio { tracks.append("시스템 오디오") }
            return "녹음 중 · " + tracks.joined(separator: " + ")
        case .importing(let filename, let fraction):
            return "\(filename) · \(Int(fraction * 100))%"
        case .processing(_, let fraction):
            return "\(Int(fraction * 100))% 완료"
        }
    }

    /// The failure behind "모델 준비에 실패했습니다", with a way out.
    ///
    /// Shown inline rather than as an alert: the app still records and imports (the pipeline
    /// re-attempts the download when it actually needs the models), so this is not blocking
    /// enough to interrupt, but it is specific enough to deserve the real reason and a retry.
    @ViewBuilder
    private var modelStatusView: some View {
        if model.phase == .idle, let error = model.modelErrorMessage {
            VStack(alignment: .leading, spacing: 4) {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button("모델 다운로드 다시 시도") {
                    Task { await model.prepareModels() }
                }
                .controlSize(.small)
            }
        }
    }

    /// Progress for whichever long-running phase is active, or `nil` when idle or recording.
    private var progressFraction: Double? {
        switch model.phase {
        case .importing(_, let fraction), .processing(_, let fraction): return fraction
        case .idle, .recording: return nil
        }
    }

    private func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}
