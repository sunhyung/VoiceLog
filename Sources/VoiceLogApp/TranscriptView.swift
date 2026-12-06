import AVFoundation
import AppKit
import Observation
import SwiftUI
import VoiceLogCore

struct TranscriptView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    let recording: Recording
    /// Shared with the Record menu: both set `isConfirmingReprocess`, and `ContentView`
    /// presents the single confirm so neither path can skip it.
    @Bindable var windowState: WindowState

    @State private var player = TrackPlayer()
    @State private var draftTitle = ""
    /// Remembered across launches: whether the AI pane is wanted is a working preference, not
    /// a property of any one recording.
    @AppStorage("VoiceLog.showAIPanel") private var showsAIPanel = true
    /// Which segment, if any, is open for editing, and whether the title field has focus.
    ///
    /// Both are tracked only so the space bar can stop being a play/pause shortcut while text is
    /// being typed — a modifier-free key equivalent is matched by the window before the field
    /// editor sees it, so leaving it attached would swallow every space the user typed.
    @State private var editingSegmentID: UUID?
    @FocusState private var isTitleFocused: Bool
    @State private var isEditingWebhook = false
    @State private var webhookDraft = ""
    @State private var webhookConfirmation: String?
    @State private var isReplacing = false
    /// Which suspect transition the "다음으로 이동" button last landed on, so it cycles.
    @State private var focusedSuspect: Int?
    /// Set to ask the transcript to scroll somewhere the playhead did not choose.
    @State private var scrollTarget: UUID?
    @State private var findDraft = ""
    @State private var replaceDraft = ""
    @State private var isManagingSpeakers = false
    @State private var isAddingTag = false
    @State private var newTagDraft = ""
    @FocusState private var isFindFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                // Above the transcript rather than inside its empty state: here the words came
                // through fine and only the speaker labels are wrong, so there is a transcript
                // to read and the warning has to sit where it will be seen on the way to it.
                if let note = recording.speakerSeparationNote {
                    speakerSeparationBanner(note)
                    Divider()
                }
                if isReplacing {
                    replaceBar
                    Divider()
                }
                // Below the warnings and above the words: it is not an error, it is a way
                // through the transcript, and it belongs where someone is about to start
                // reading. Absent entirely when there is nothing to walk.
                let suspects = suspectTransitions
                if !suspects.isEmpty {
                    suspectBar(suspects)
                    Divider()
                }
                transcript
                if player.track != nil, player.duration > 0 {
                    Divider()
                    miniPlayerBar
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if showsAIPanel {
                Divider()
                IntelligencePanel(
                    model: model,
                    intelligence: intelligence,
                    recording: recording,
                    onSeekToTimestamp: { seconds in
                        Task { await jumpToTimestamp(seconds) }
                    })
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    windowState.isConfirmingReprocess = true
                } label: {
                    Label("다시 처리", systemImage: "arrow.clockwise")
                }
                .disabled(model.phase.isBusy)
                .help("현재 설정으로 전사와 화자 분리를 다시 실행합니다")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isReplacing.toggle()
                    if isReplacing { isFindFocused = true }
                } label: {
                    Label("찾아 바꾸기", systemImage: "text.magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(recording.segments.isEmpty)
                .help("전사문에서 찾아 바꾸기 (⇧⌘F)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsAIPanel.toggle()
                } label: {
                    Label("AI 패널", systemImage: "sparkles")
                }
                .help(showsAIPanel ? "AI 패널 숨기기" : "AI 패널 보기")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ForEach(0..<RecorderViewModel.textSizeNames.count, id: \.self) { index in
                        Button {
                            model.transcriptTextSize = index
                        } label: {
                            if model.transcriptTextSize == index {
                                Label(
                                    RecorderViewModel.textSizeNames[index],
                                    systemImage: "checkmark")
                            } else {
                                Text(RecorderViewModel.textSizeNames[index])
                            }
                        }
                    }
                } label: {
                    Label("텍스트 크기", systemImage: "textformat.size")
                }
                .help("전사문 글자 크기 (⌘+ / ⌘-)")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    // Formats first, translations as sub-menus. A translated transcript is the
                    // point of translating at all — subtitles in the viewer's language — so it
                    // belongs in the same menu as the original, not behind a separate flow.
                    ForEach(TranscriptFormat.allCases) { format in
                        Button(format.displayName) { export(as: format, translation: nil) }
                    }
                    Divider()
                    Button("PDF") { exportDocument(.pdf, translation: nil) }
                    Button("Word (.docx)") { exportDocument(.docx, translation: nil) }
                    Divider()
                    Button(
                        model.hasObsidianVault ? "Obsidian 볼트로 보내기" : "Obsidian 볼트 지정…"
                    ) {
                        sendToObsidian()
                    }
                    Button(model.hasWebhook ? "웹훅으로 보내기" : "웹훅 주소 설정…") {
                        sendToWebhook()
                    }
                    if let translations = recording.translations, !translations.isEmpty {
                        Divider()
                        ForEach(translations) { translation in
                            Menu(translation.displayName) {
                                ForEach(TranscriptFormat.allCases) { format in
                                    Button(format.displayName) {
                                        export(as: format, translation: translation)
                                    }
                                }
                                Divider()
                                Button("PDF") { exportDocument(.pdf, translation: translation) }
                                Button("Word (.docx)") {
                                    exportDocument(.docx, translation: translation)
                                }
                            }
                        }
                    }
                } label: {
                    Label("내보내기", systemImage: "square.and.arrow.up")
                }
                .disabled(recording.segments.isEmpty)
            }
        }
        // The reprocess confirm lives in `ContentView`, shared with the Record menu.
        .sheet(isPresented: $isEditingWebhook) {
            WebhookSettingsSheet(current: model.webhookURL) { url in
                model.setWebhookURL(url)
                Task {
                    if await model.sendToWebhook(recording) {
                        webhookConfirmation = "웹훅으로 보냈습니다."
                    }
                }
            }
        }
        .alert(
            "완료",
            isPresented: Binding(
                get: { webhookConfirmation != nil },
                set: { if !$0 { webhookConfirmation = nil } })
        ) {
            Button("확인", role: .cancel) { webhookConfirmation = nil }
        } message: {
            Text(webhookConfirmation ?? "")
        }
        .onAppear { draftTitle = recording.title }
        .onChange(of: recording.id) {
            draftTitle = recording.title
            player.stop()
        }
        .onDisappear { player.stop() }
    }

    // MARK: - Header

    /// Speaker changes that cut a sentence in half, in transcript order.
    ///
    /// Computed rather than stored, so it follows every correction: fix one and it leaves the
    /// list. Cheap enough to do on the fly — it walks the segments once and looks at the tail
    /// of each turn.
    private var suspectTransitions: [TranscriptAttribution.Suspect] {
        TranscriptAttribution.report(segments: recording.segments).suspects
    }

    /// Offers to walk the places where diarization most likely handed words to the wrong person.
    ///
    /// Measured, an hour of meeting holds about thirty of these and no diarization setting
    /// reduces them — ``DiarizationEngine`` carries that table. Thirty is a workable number by
    /// hand and an unfindable one by eye, which is the whole reason this is here: the detector
    /// already existed for measurement, and the person reading the transcript is the one who
    /// needs it.
    @ViewBuilder
    private func suspectBar(_ suspects: [TranscriptAttribution.Suspect]) -> some View {
        HStack(spacing: 10) {
            Label(
                "참석자가 바뀐 \(suspects.count)곳이 문장 중간에서 끊깁니다",
                systemImage: "scissors"
            )
            .font(.caption)
            .foregroundStyle(Color.secondary)

            Spacer()

            if let index = focusedSuspect {
                Text("\(index + 1)/\(suspects.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.secondary)
            }
            Button("다음으로 이동") {
                let next = focusedSuspect.map { ($0 + 1) % suspects.count } ?? 0
                focusedSuspect = next
                scrollTarget = suspects[next].segmentID
            }
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    /// Explains why the speaker labels may be wrong, and — for the one case that is fixable
    /// from here — offers the fix rather than only describing it.
    ///
    /// A collapse to one speaker is undone by naming the number of attendees and running again,
    /// and the count lives in the sidebar, which is where someone reading a transcript is least
    /// likely to look. So the picker is repeated here, next to the sentence that asks for it.
    /// ``SpeakerSeparationNote/failed`` gets no controls: re-running with a speaker count does
    /// not fix a diarizer that errored.
    @ViewBuilder
    private func speakerSeparationBanner(_ note: SpeakerSeparationNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(note.message, systemImage: "person.2.slash")
                .font(.caption)
                .foregroundStyle(Color.orange)
                .frame(maxWidth: .infinity, alignment: .leading)

            if note == .collapsedToOneSpeaker {
                HStack(spacing: 8) {
                    Picker("참석자 수", selection: $model.expectedSpeakers) {
                        Text("자동").tag(0)
                        ForEach(2...12, id: \.self) { count in
                            Text("\(count)명").tag(count)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 110)

                    // Disabled on 자동 because that is the setting that produced this banner:
                    // re-running unchanged would spend minutes reaching the same result.
                    Button("다시 처리") { windowState.isConfirmingReprocess = true }
                        .disabled(model.phase.isBusy || model.expectedSpeakers == 0)
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("제목", text: $draftTitle)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .focused($isTitleFocused)
                    .onSubmit {
                        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty, trimmed != recording.title else { return }
                        Task { await model.rename(recording, to: trimmed) }
                    }

                Button {
                    Task { await model.togglePinned(recording) }
                } label: {
                    Image(systemName: recording.pinned ? "pin.fill" : "pin")
                        .font(.callout)
                        .foregroundStyle(recording.pinned ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(recording.pinned ? "고정 해제" : "상단에 고정")
                .accessibilityLabel(recording.pinned ? "고정 해제" : "상단에 고정")
            }

            HStack(spacing: 8) {
                Text(recording.createdAt, format: .dateTime.year().month().day().hour().minute())
                Text("·")
                Text(durationText)
                    .monospacedDigit()

                if recording.speakers.count >= 4 {
                    Text("·")
                    Button {
                        isManagingSpeakers.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "person.2")
                                .font(.caption)
                            Text("참석자 \(recording.speakers.count)명")
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.quaternary.opacity(0.45), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help("참석자 이름 수정 및 합치기")
                    .popover(isPresented: $isManagingSpeakers, arrowEdge: .bottom) {
                        speakerManagerPopover
                    }
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            tagStrip

            if !recording.speakers.isEmpty, recording.speakers.count < 4 {
                speakerLegend
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private var tagStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(recording.tagList, id: \.self) { tag in
                    HStack(spacing: 4) {
                        Text("#\(tag)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await model.removeTag(tag, from: recording) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("\(tag) 태그 제거")
                        .accessibilityLabel("\(tag) 태그 제거")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.45), in: .capsule)
                }

                Button {
                    newTagDraft = ""
                    isAddingTag.toggle()
                } label: {
                    Label(recording.tagList.isEmpty ? "태그 추가" : "추가", systemImage: "tag")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary.opacity(0.28), in: .capsule)
                }
                .buttonStyle(.plain)
                .help("이 녹음에 태그 추가")
                .popover(isPresented: $isAddingTag, arrowEdge: .bottom) {
                    tagEditorPopover
                }
            }
        }
        .scrollClipDisabled()
    }

    private var tagEditorPopover: some View {
        let suggestions = model.allTags.filter { candidate in
            !recording.tagList.contains {
                $0.localizedCaseInsensitiveCompare(candidate) == .orderedSame
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("태그 추가")
                .font(.headline)

            HStack(spacing: 6) {
                TextField("예: 스프린트, 1on1", text: $newTagDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitNewTag)
                Button("추가", action: commitNewTag)
                    .disabled(Recording.normalizedTag(newTagDraft) == nil)
            }

            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("기존 태그")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SpeakerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(suggestions.prefix(12), id: \.self) { tag in
                            Button {
                                Task { await model.addTag(tag, to: recording) }
                                isAddingTag = false
                            } label: {
                                Text("#\(tag)")
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.quaternary.opacity(0.5), in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 250)
    }

    private func commitNewTag() {
        guard let clean = Recording.normalizedTag(newTagDraft) else { return }
        newTagDraft = ""
        isAddingTag = false
        Task { await model.addTag(clean, to: recording) }
    }

    /// Docked bottom mini player bar for the loaded track.
    ///
    /// Anchored below the transcript rather than inside the header so starting playback never
    /// shifts the reading position, and includes a playback-speed toggle for scanning long calls.
    private var miniPlayerBar: some View {
        HStack(spacing: 10) {
            Button {
                skip(forward: false)
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .help("이전 발언")
            .accessibilityLabel("이전 발언")

            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 14)
            }
            .keyboardShortcut(isTypingText ? nil : KeyboardShortcut(.space, modifiers: []))
            .help(player.isPlaying ? "일시정지 (스페이스)" : "재생 (스페이스)")
            .accessibilityLabel(player.isPlaying ? "일시정지" : "재생")

            Button {
                skip(forward: true)
            } label: {
                Image(systemName: "forward.end.fill")
            }
            .help("다음 발언")
            .accessibilityLabel("다음 발언")

            Text(timecode(player.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Slider(
                value: Binding(
                    get: { player.currentTime },
                    set: { player.seek(to: $0) }),
                in: 0...max(player.duration, 0.1)
            )
            .controlSize(.small)

            Text(timecode(player.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                player.cycleRate()
            } label: {
                Text(player.rateLabel)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.5), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("재생 속도 변경 (1x · 1.25x · 1.5x · 2x)")

            Text(player.track == .microphone ? "내 마이크" : "상대 오디오")
                .font(.caption2)
                .foregroundStyle(.tertiary)

            Button {
                player.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("재생 닫기")
            .accessibilityLabel("재생 닫기")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var isTypingText: Bool {
        isTitleFocused || editingSegmentID != nil || isReplacing || isAddingTag
    }

    /// Replaces a term everywhere it appears in this transcript.
    ///
    /// The count is shown on the button rather than after the fact. Replacing across a whole
    /// meeting is a large, invisible edit — invisible because the segments that changed are
    /// mostly scrolled off screen — so the number is the one chance to notice that a search
    /// matched far more, or far less, than intended.
    private var replaceBar: some View {
        HStack(spacing: 8) {
            TextField("찾을 낱말", text: $findDraft)
                .textFieldStyle(.roundedBorder)
                .focused($isFindFocused)
                .frame(maxWidth: 200)

            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField("바꿀 낱말 (비우면 삭제)", text: $replaceDraft)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
                .onSubmit(replaceAll)

            Button("\(matchCount)곳 바꾸기", action: replaceAll)
                .disabled(matchCount == 0)

            Spacer(minLength: 0)

            Button {
                isReplacing = false
                findDraft = ""
                replaceDraft = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("찾아 바꾸기 닫기")
            .keyboardShortcut(.escape, modifiers: [])
            .help("닫기")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.25))
    }

    /// Reader-style sizes from the toolbar / View menu: coarse steps, each visibly different,
    /// all Dynamic-Type native. Applied to sentences, not chrome.
    private var transcriptBodyFont: Font {
        switch model.transcriptTextSize {
        case 0: return .callout
        case 2: return .title3
        case 3: return .title2
        default: return .body
        }
    }

    private var matchCount: Int {
        model.matchCount(for: findDraft, in: recording)
    }

    private func replaceAll() {
        let search = findDraft
        let replacement = replaceDraft
        guard model.matchCount(for: search, in: recording) > 0 else { return }
        Task {
            await model.replaceAll(search, with: replacement, in: recording)
            // Left open with the terms intact: a second term usually follows the first, and
            // clearing the fields would make every correction start from an empty bar.
            findDraft = ""
            replaceDraft = ""
            isFindFocused = true
        }
    }

    /// Moves the playhead to the neighbouring segment on the track being heard.
    private func skip(forward: Bool) {
        guard let track = player.track else { return }
        let target =
            forward
            ? PlaybackCursor.segment(
                after: player.currentTime, in: recording.segments, track: track)
            : PlaybackCursor.segment(
                before: player.currentTime, in: recording.segments, track: track)
        guard let target else { return }
        player.seek(to: target.range.start)
    }

    /// The segment currently being heard, if any — `nil` while paused, so a stopped transcript
    /// does not sit with one line lit as though it were still playing.
    private var activeSegmentID: UUID? {
        guard player.isPlaying, let track = player.track else { return nil }
        return PlaybackCursor.activeSegment(
            in: recording.segments, track: track, at: player.currentTime)?.id
    }

    private func timecode(_ time: TimeInterval) -> String {
        let total = Int(max(0, time))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }

    /// Speaker names are editable in place. For an in-person recording this is the only way
    /// the transcript can gain a "나" — the diarizer separates the voices in a shared room but
    /// cannot know which one is the person holding the Mac.
    private var speakerLegend: some View {
        SpeakerFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(recording.speakers) { speaker in
                // The merge control lives on the chip itself as a visible menu, not a
                // right-click: this chip is mostly a TextField, and on macOS a
                // right-click there opens the field editor's cut/copy/paste menu.
                SpeakerNameField(
                    speaker: speaker,
                    mergeTargets: recording.speakers.filter { $0.id != speaker.id },
                    onCommit: { newName in
                        Task {
                            await model.renameSpeaker(
                                withID: speaker.id, in: recording, to: newName)
                        }
                    },
                    onMerge: { other in
                        Task {
                            await model.mergeSpeaker(
                                withID: speaker.id, into: other.id, in: recording)
                        }
                    })
            }
        }
        .help("참석자 이름을 눌러 바꿀 수 있습니다. 한 사람이 둘로 나뉘었다면 이름 옆 … 메뉴에서 합치세요.")
    }

    private var speakerManagerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("참석자 관리 (\(recording.speakers.count)명)")
                .font(.headline)
            Text("이름을 눌러 바꾸거나, 한 사람이 둘로 나뉘었다면 옆 … 메뉴에서 합치세요.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recording.speakers) { speaker in
                        SpeakerNameField(
                            speaker: speaker,
                            mergeTargets: recording.speakers.filter { $0.id != speaker.id },
                            onCommit: { newName in
                                Task {
                                    await model.renameSpeaker(
                                        withID: speaker.id, in: recording, to: newName)
                                }
                            },
                            onMerge: { other in
                                Task {
                                    await model.mergeSpeaker(
                                        withID: speaker.id, into: other.id, in: recording)
                                }
                            })
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 260)
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcript: some View {
        if recording.segments.isEmpty {
            // The reason is worked out at transcription time and stored. Without it this said
            // only that there was nothing, which reads as a broken app when the actual cause —
            // a clip below the engine's floor, a muted microphone — is specific and fixable.
            ContentUnavailableView(
                "전사된 내용이 없습니다",
                systemImage: "text.badge.xmark",
                description: Text(
                    recording.emptyTranscriptReason?.message
                        ?? "녹음은 저장되어 있습니다. 전사가 실패했다면 언어 설정을 확인해 보세요."))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    let highlighted = model.matchingSegmentIDs(in: recording)
                    let active = activeSegmentID
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(recording.segments.enumerated()), id: \.element.id) {
                            index, segment in
                            SegmentRow(
                                segment: segment,
                                speaker: recording.speaker(withID: segment.speakerID),
                                fallbackName: recording.displayName(
                                    forSpeakerID: segment.speakerID),
                                showsSpeaker: TranscriptGrouping.showsSpeaker(
                                    at: index, in: recording.segments),
                                speakers: recording.speakers,
                                isSearchHit: highlighted.contains(segment.id),
                                isPlaying: active == segment.id,
                                bodyFont: transcriptBodyFont,
                                onAssignSpeaker: { speakerID in
                                    Task {
                                        await model.assignSpeaker(
                                            withID: speakerID, toSegmentWithID: segment.id,
                                            in: recording)
                                    }
                                },
                                onAssignNewSpeaker: { name in
                                    Task {
                                        await model.assignNewSpeaker(
                                            named: name, toSegmentWithID: segment.id,
                                            in: recording)
                                    }
                                },
                                onEditingChanged: { editing in
                                    editingSegmentID = editing ? segment.id : nil
                                },
                                onPlay: { Task { await play(segment) } },
                                onEdit: { newText in
                                    Task {
                                        await model.updateSegment(
                                            withID: segment.id, in: recording, to: newText)
                                    }
                                },
                                onSplitAtCurrentTime: (player.isPlaying && player.track == segment.track && player.currentTime > segment.range.start && player.currentTime < segment.range.end && segment.text.count >= 2) ? {
                                    let splitTime = player.currentTime
                                    let fraction = (splitTime - segment.range.start) / (segment.range.end - segment.range.start)
                                    let charIndex = max(1, min(segment.text.count - 1, Int(round(Double(segment.text.count) * fraction))))
                                    let splitIdx = segment.text.index(segment.text.startIndex, offsetBy: charIndex)
                                    let prefix = String(segment.text[..<splitIdx])
                                    let suffix = String(segment.text[splitIdx...])
                                    Task {
                                        await model.splitSegment(
                                            withID: segment.id, in: recording,
                                            atTime: splitTime, prefixText: prefix, suffixText: suffix)
                                    }
                                } : nil,
                                onSplitAtTextOffset: { offset in
                                    Task {
                                        await model.splitSegment(withID: segment.id, in: recording, atCharacterOffset: offset)
                                    }
                                },
                                onMergeWithPrevious: (index > 0 && recording.segments[index - 1].track == segment.track) ? {
                                    let prevID = recording.segments[index - 1].id
                                    Task {
                                        await model.mergeSegments(firstID: prevID, secondID: segment.id, in: recording)
                                    }
                                } : nil,
                                onMergeWithNext: (index + 1 < recording.segments.count && recording.segments[index + 1].track == segment.track) ? {
                                    let nextID = recording.segments[index + 1].id
                                    Task {
                                        await model.mergeSegments(firstID: segment.id, secondID: nextID, in: recording)
                                    }
                                } : nil)
                                .id(segment.id)
                        }
                    }
                    .padding(16)
                }
                // Follows the audio, but only when the highlight actually moves to a new line —
                // scrolling on every tick would fight the user the moment they scrolled away.
                .onChange(of: activeSegmentID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
                // Jumping to a suspect transition. Separate from the playhead so the two do not
                // overwrite each other, and cleared afterwards so asking for the same line
                // twice in a row still moves.
                .onChange(of: scrollTarget) { _, id in
                    guard let id else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                    scrollTarget = nil
                }
            }
        }
    }

    private func play(_ segment: TranscriptSegment) async {
        guard let url = await model.trackURL(for: recording, track: segment.track) else { return }
        player.play(url: url, track: segment.track, from: segment.range.start)
    }

    /// Scrolls the transcript to the segment matching an AI citation timestamp and starts
    /// playback from that moment when the corresponding audio track is available.
    private func jumpToTimestamp(_ seconds: TimeInterval) async {
        let clamped = max(0, min(seconds, recording.duration > 0 ? recording.duration : seconds))
        if let segment = NoteTimestamps.targetSegment(in: recording, at: clamped) {
            scrollTarget = segment.id
            if let url = await model.trackURL(for: recording, track: segment.track) {
                player.play(url: url, track: segment.track, from: clamped)
                return
            }
        }
        // Fallback when the matched segment's track is unavailable (or there are no segments).
        for track in [AudioTrack.system, AudioTrack.microphone] {
            if let url = await model.trackURL(for: recording, track: track) {
                player.play(url: url, track: track, from: clamped)
                return
            }
        }
    }

    private var durationText: String {
        let total = Int(recording.duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d분 %02d초", minutes, secs)
    }

    // MARK: - Export

    /// Files the transcript into the Obsidian vault, asking for one the first time.
    ///
    /// The note is revealed in the Finder afterwards. An integration that writes a file
    /// somewhere and says nothing leaves the user to go hunting for it.
    private func sendToObsidian() {
        if model.obsidianVaultURL == nil {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "볼트 선택"
            panel.message = "전사문을 노트로 저장할 Obsidian 볼트 폴더를 고르세요."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            model.setObsidianVault(url)
        }
        Task {
            if let note = await model.sendToObsidian(recording) {
                NSWorkspace.shared.activateFileViewerSelecting([note])
            }
        }
    }

    /// POSTs the transcript to the configured hook, asking for a URL the first time.
    private func sendToWebhook() {
        guard model.hasWebhook else {
            isEditingWebhook = true
            return
        }
        Task {
            if await model.sendToWebhook(recording) {
                webhookConfirmation = "웹훅으로 보냈습니다."
            }
        }
    }

    private func exportDocument(_ format: DocumentFormat, translation: TranslatedTranscript?) {
        let subject = translation.map { recording.applyingTranslation($0) } ?? recording

        let panel = NSSavePanel()
        var name = TranscriptExporter.suggestedFilename(for: subject, document: format)
        if let translation {
            let stem = (name as NSString).deletingPathExtension
            name = "\(stem).\(translation.languageIdentifier).\(format.fileExtension)"
        }
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Rendering can take a moment on a long meeting, and it does not need the main thread.
        Task.detached {
            let data = format.data(for: subject)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                await MainActor.run { model.errorMessage = error.localizedDescription }
            }
        }
    }

    private func export(as format: TranscriptFormat, translation: TranslatedTranscript?) {
        // The exported recording is the original with its text swapped, so timings and speakers
        // survive; only the words change.
        let subject = translation.map { recording.applyingTranslation($0) } ?? recording

        let panel = NSSavePanel()
        var name = TranscriptExporter.suggestedFilename(for: subject, format: format)
        if let translation {
            // Distinguishes the file on disk, where two exports of one meeting would otherwise
            // be indistinguishable until opened.
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            name = "\(stem).\(translation.languageIdentifier).\(ext)"
        }
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.transcript(for: subject, as: format)
                .write(to: url, atomically: true, encoding: .utf8)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Webhook settings

/// Collects the hook URL, owning the text being typed.
///
/// Its own view rather than a closure reading `TranscriptView`'s state — a sheet inside a
/// `NavigationSplitView` whose body reads the presenting view's publishable properties is the
/// shape behind this app's sidebar-toggle crash.
private struct WebhookSettingsSheet: View {
    let current: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var url = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("웹훅 주소")
                .font(.headline)
            TextField("https://hooks.zapier.com/…", text: $url)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 420)
                .onSubmit(save)
            Text("전사문이 JSON으로 POST됩니다. Zapier·Make·n8n 모두 같은 방식입니다.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if WebhookSender.isInsecure(url) {
                // Worth saying out loud: the transcript is the contents of a private meeting.
                Label(
                    "https가 아닙니다. 전사문이 암호화되지 않은 채 전송됩니다.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("취소") { dismiss() }
                Button("저장하고 보내기", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!WebhookSender.isValidURL(url))
            }
        }
        .padding(18)
        .onAppear { url = current }
    }

    private func save() {
        guard WebhookSender.isValidURL(url) else { return }
        onSave(url)
        dismiss()
    }
}

// MARK: - Editable speaker name

private struct SpeakerNameField: View {
    let speaker: Speaker
    /// Everyone else in the recording — the merge candidates. Empty when there is nobody
    /// to merge into, and then no merge control is shown.
    let mergeTargets: [Speaker]
    let onCommit: (String) -> Void
    let onMerge: (Speaker) -> Void

    @State private var draft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(SpeakerPalette.color(for: speaker.colorIndex))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            TextField("이름", text: $draft)
                .textFieldStyle(.plain)
                .font(.caption)
                .focused($isFocused)
                .frame(width: 72)
                .onSubmit { commit() }
                // Committing on focus loss too: clicking away is how people expect an inline
                // field to save, and losing the edit silently would be worse than saving it.
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
            if !mergeTargets.isEmpty {
                Menu {
                    // Every other speaker is a candidate, so the question stays "who is
                    // this really?" rather than a separate merge mode to enter and leave.
                    ForEach(mergeTargets) { other in
                        Button("‘\(other.displayName)’(으)로 합치기") {
                            onMerge(other)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel("\(speaker.displayName) 합치기")
                .help("다른 참석자와 합치기")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(isFocused ? 0.8 : 0.35), in: .capsule)
        .onAppear { draft = speaker.displayName }
        .onChange(of: speaker.displayName) { _, name in
            // Keep in step when the recording is reloaded after a save elsewhere.
            if !isFocused { draft = name }
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draft = speaker.displayName  // reject a blank name rather than persist it
            return
        }
        guard trimmed != speaker.displayName else { return }
        onCommit(trimmed)
    }
}

// MARK: - Segment row

private struct SegmentRow: View {
    let segment: TranscriptSegment
    let speaker: Speaker?
    let fallbackName: String
    /// False for a segment that continues the previous speaker's turn.
    let showsSpeaker: Bool
    /// Everyone in this recording, so a line can be handed to one of them.
    let speakers: [Speaker]
    let isSearchHit: Bool
    /// True while the audio for this segment is the audio being heard.
    let isPlaying: Bool
    /// Reader size from the toolbar / View menu. Applied to the sentence and its editor;
    /// names and timecodes stay put so the page keeps its structure at every size.
    let bodyFont: Font
    let onAssignSpeaker: (String) -> Void
    let onAssignNewSpeaker: (String) -> Void
    /// Reported so the view above can stand down keyboard shortcuts while text is being typed.
    let onEditingChanged: (Bool) -> Void
    let onPlay: () -> Void
    let onEdit: (String) -> Void
    let onSplitAtCurrentTime: (() -> Void)?
    let onSplitAtTextOffset: ((Int) -> Void)?
    let onMergeWithPrevious: (() -> Void)?
    let onMergeWithNext: (() -> Void)?

    @State private var isEditing = false
    @State private var isHovered = false
    @State private var draft = ""
    @State private var isNamingSpeaker = false
    @State private var newSpeakerDraft = ""
    @State private var isSplittingByWord = false
    @State private var splitWordDraft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                // A continuing turn keeps the timecode and drops the name. Repeating it down a
                // two-minute answer turns the page into a column of the same word, and the
                // reader only needs it where it changes.
                if showsSpeaker {
                    Circle()
                        .fill(SpeakerPalette.color(for: speaker?.colorIndex ?? 0))
                        .frame(width: 9, height: 9)
                    Text(speaker?.displayName ?? fallbackName)
                        .font(.callout.weight(.semibold))
                }
                Button(timecode) { onPlay() }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("이 지점부터 재생")

                Spacer(minLength: 0)

                // Subtle hover quick actions surface editing, playback, and split/merge controls
                // without cluttering the page at rest or shifting row height.
                HStack(spacing: 8) {
                    Button {
                        onPlay()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("이 지점부터 재생")

                    Button {
                        beginEditing()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("텍스트 수정")

                    Menu {
                        segmentActionMenuItems
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("발언 작업")
                }
                .opacity(isHovered && !isEditing ? 1 : 0)
                .allowsHitTesting(isHovered && !isEditing)
            }

            if isEditing {
                // A recogniser is never perfect, so the text is directly correctable. Multi-line
                // because segments are sentences, not words.
                TextEditor(text: $draft)
                    .font(bodyFont)
                    .focused($isFocused)
                    .frame(minHeight: 60)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
                    .onAppear { isFocused = true }
                    .onSubmit(commit)
                HStack(spacing: 8) {
                    Button("저장", action: commit)
                        .keyboardShortcut(.return, modifiers: .command)
                    Button("취소") { endEditing() }
                        .keyboardShortcut(.escape, modifiers: [])
                }
                .controlSize(.small)
                .font(.caption)
            } else {
                Text(segment.text)
                    .font(bodyFont)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, isSearchHit ? 4 : 0)
                    .background(
                        isSearchHit ? Color.yellow.opacity(0.28) : .clear,
                        in: .rect(cornerRadius: 4)
                    )
                    // On the line itself, because that is where a misattribution is spotted —
                    // reading a sentence and knowing it was somebody else who said it.
                    .contextMenu {
                        segmentActionMenuItems
                    }
                    .onTapGesture(count: 2) { beginEditing() }
            }
        }
        // The band marks the line being heard. It is drawn behind the whole row rather than
        // behind the text so it stays readable next to a search hit, which tints the text itself.
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isPlaying
                ? Color.accentColor.opacity(0.14)
                : (isHovered ? Color.primary.opacity(0.035) : .clear),
            in: .rect(cornerRadius: 8)
        )
        .onHover { isHovered = $0 }
        .overlay(alignment: .leading) {
            if isPlaying {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3)
            }
        }
        // The participant diarization never separated out has no entry to pick from, so one is
        // named here and the line handed to them in the same step.
        .alert("새 참석자로 지정", isPresented: $isNamingSpeaker) {
            TextField("이름", text: $newSpeakerDraft)
            Button("지정") {
                let name = newSpeakerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                onAssignNewSpeaker(name)
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("이 발언을 새 참석자에게 배정합니다.")
        }
        .alert("단어 위치에서 문장 분할", isPresented: $isSplittingByWord) {
            TextField("분할 기준 단어", text: $splitWordDraft)
            Button("분할") {
                let trimmed = splitWordDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                    let range = segment.text.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive])
                else { return }
                let lowerOffset = segment.text.distance(from: segment.text.startIndex, to: range.lowerBound)
                if lowerOffset > 0 {
                    onSplitAtTextOffset?(lowerOffset)
                } else {
                    // When the user typed the opening word of the sentence, split right after
                    // it (or before a second occurrence if one exists) instead of doing nothing.
                    let afterFirst = range.upperBound
                    if let secondRange = segment.text.range(
                        of: trimmed,
                        options: [.caseInsensitive, .diacriticInsensitive],
                        range: afterFirst..<segment.text.endIndex)
                    {
                        let secondOffset = segment.text.distance(
                            from: segment.text.startIndex, to: secondRange.lowerBound)
                        if secondOffset > 0 {
                            onSplitAtTextOffset?(secondOffset)
                        }
                    } else {
                        let upperOffset = segment.text.distance(
                            from: segment.text.startIndex, to: range.upperBound)
                        if upperOffset > 0, upperOffset < segment.text.count {
                            onSplitAtTextOffset?(upperOffset)
                        }
                    }
                }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("입력한 단어의 앞(첫 단어인 경우 뒤) 지점을 기준으로 문장을 둘로 나눕니다.")
        }
    }

    @ViewBuilder
    private var segmentActionMenuItems: some View {
        Button("텍스트 수정") { beginEditing() }
        if speakers.count > 1 {
            Menu("참석자 지정") {
                ForEach(speakers.filter { $0.id != segment.speakerID }) { other in
                    Button(other.displayName) { onAssignSpeaker(other.id) }
                }
            }
        }
        Button("새 참석자로 지정…") {
            newSpeakerDraft = ""
            isNamingSpeaker = true
        }
        Divider()
        if let onSplitAtCurrentTime {
            Button("현재 재생 위치에서 문장 분할") {
                onSplitAtCurrentTime()
            }
        }
        if onSplitAtTextOffset != nil {
            Button("특정 단어 위치에서 문장 분할…") {
                splitWordDraft = ""
                isSplittingByWord = true
            }
        }
        if let onMergeWithPrevious {
            Button("이전 문장과 합치기") {
                onMergeWithPrevious()
            }
        }
        if let onMergeWithNext {
            Button("다음 문장과 합치기") {
                onMergeWithNext()
            }
        }
    }

    private func beginEditing() {
        draft = segment.text
        isEditing = true
        onEditingChanged(true)
    }

    private func endEditing() {
        isEditing = false
        onEditingChanged(false)
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        endEditing()
        // A blank edit is treated as a cancel: deleting a segment is a different decision.
        guard !trimmed.isEmpty, trimmed != segment.text else { return }
        onEdit(trimmed)
    }

    private var timecode: String {
        let total = Int(segment.range.start)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}

// MARK: - Playback

/// Plays one track at a time and reports where the playhead is.
///
/// Only a single track plays at once: the microphone and system files are separate streams,
/// and playing the one a segment actually came from is both simpler and less confusing than
/// mixing them live. `currentTime` is republished on a timer rather than read on demand, so the
/// transcript can follow the audio without every view polling an `AVAudioPlayer`.
@MainActor
@Observable
final class TrackPlayer {
    private(set) var isPlaying = false
    /// Seconds from the start of the loaded track. Kept current while playing, and after a seek.
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Which of the recording's two files is loaded, so the transcript knows whose lines to
    /// follow. `nil` until something has been played.
    private(set) var track: AudioTrack?
    /// Playback speed multiplier (`1.0`, `1.25`, `1.5`, `2.0`).
    private(set) var rate: Float = 1.0

    private static let supportedRates: [Float] = [1.0, 1.25, 1.5, 2.0]

    var rateLabel: String {
        rate == floor(rate) ? "\(Int(rate))x" : String(format: "%gx", rate)
    }

    private var player: AVAudioPlayer?
    private var currentURL: URL?
    private var ticker: Timer?

    /// Fine enough that the highlight lands on the right line as it is spoken, coarse enough
    /// that a long meeting is not re-laying-out the transcript sixty times a second.
    private static let tickInterval: TimeInterval = 0.1

    func cycleRate() {
        let idx = Self.supportedRates.firstIndex(of: rate) ?? 0
        let next = Self.supportedRates[(idx + 1) % Self.supportedRates.count]
        rate = next
        player?.rate = next
    }

    func play(url: URL, track: AudioTrack, from offset: TimeInterval) {
        load(url: url, track: track)
        guard let player else { return }
        player.rate = rate
        player.currentTime = clamp(offset)
        currentTime = player.currentTime
        player.play()
        isPlaying = true
        startTicking()
    }

    /// Resumes where playback left off.
    func resume() {
        guard let player else { return }
        player.rate = rate
        player.play()
        isPlaying = true
        startTicking()
    }

    func pause() {
        player?.pause()
        isPlaying = false
        stopTicking()
    }

    func toggle() {
        isPlaying ? pause() : resume()
    }

    /// Moves the playhead without changing whether audio is running, so scrubbing during
    /// playback keeps playing and scrubbing while paused stays paused.
    func seek(to time: TimeInterval) {
        guard let player else { return }
        player.currentTime = clamp(time)
        currentTime = player.currentTime
    }

    func stop() {
        player?.stop()
        player = nil
        currentURL = nil
        track = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        stopTicking()
    }

    // MARK: - Private

    private func load(url: URL, track: AudioTrack) {
        guard currentURL != url || player == nil else { return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.enableRate = true
        player?.rate = rate
        player?.prepareToPlay()
        currentURL = url
        self.track = track
        duration = player?.duration ?? 0
        currentTime = 0
    }

    private func clamp(_ time: TimeInterval) -> TimeInterval {
        min(max(0, time), max(0, duration - 0.05))
    }

    private func startTicking() {
        stopTicking()
        ticker = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                // AVAudioPlayer parks `currentTime` at the end once it finishes; without this
                // the transport would still read as playing after the audio had stopped.
                if !player.isPlaying {
                    self.isPlaying = false
                    self.stopTicking()
                }
            }
        }
    }

    private func stopTicking() {
        ticker?.invalidate()
        ticker = nil
    }
}

// MARK: - Speaker flow layout

/// Wraps speaker chips onto multiple lines when a meeting has many participants, without
/// inflating the split-view column's minimum width or minimum height during AppKit's
/// zero-width fitting probe.
private struct SpeakerFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 10
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }

        // During AppKit's minimum-size probe (`proposal.width == 0`), report the single
        // widest chip and single row height so the enclosing NSSplitView column can shrink
        // freely instead of locking its minimum width or height to all chips stacked.
        guard let maxWidth = proposal.width, maxWidth > 0, maxWidth.isFinite else {
            let maxChipWidth = sizes.map(\.width).max() ?? 0
            let maxChipHeight = sizes.map(\.height).max() ?? 0
            return CGSize(width: maxChipWidth, height: maxChipHeight)
        }

        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for size in sizes {
            let neededWidth = rowWidth == 0 ? size.width : rowWidth + horizontalSpacing + size.width
            if rowWidth > 0, neededWidth > maxWidth {
                maxRowWidth = max(maxRowWidth, rowWidth)
                totalHeight += rowHeight + verticalSpacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = neededWidth
                rowHeight = max(rowHeight, size.height)
            }
        }
        maxRowWidth = max(maxRowWidth, rowWidth)
        totalHeight += rowHeight

        return CGSize(width: max(maxRowWidth, maxWidth), height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let maxWidth = bounds.width
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.minX + maxWidth {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Colours

enum SpeakerPalette {
    /// Distinct hues that stay legible in both light and dark mode.
    private static let colors: [Color] = [
        .blue, .orange, .purple, .teal, .pink, .green, .indigo, .brown,
    ]

    static func color(for index: Int) -> Color {
        colors[abs(index) % colors.count]
    }
}
