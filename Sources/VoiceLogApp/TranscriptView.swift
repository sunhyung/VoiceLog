import AVFoundation
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VoiceLogCore

struct TranscriptView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    let recording: Recording
    /// Shared with the Record menu: both set `isConfirmingReprocess`, and `ContentView`
    /// presents the single confirm so neither path can skip it.
    @Bindable var windowState: WindowState

    @State private var player = TrackPlayer()
    @State private var playbackKeyMonitor = PlaybackKeyMonitor()
    @State private var draftTitle = ""
    /// Remembered across launches: whether the AI pane is wanted is a working preference, not
    /// a property of any one recording.
    @AppStorage("VoiceLog.showAIPanel") private var showsAIPanel = true
    @AppStorage("VoiceLog.aiPanelWidth") private var aiPanelWidth: Double = 340
    @State private var aiPanelDragStartWidth: Double?
    @State private var selectedTranslationID: String?
    @State private var showsOriginalWithTranslation = true
    /// Which segment, if any, is open for editing, and whether the title field has focus.
    ///
    /// Both are tracked only so the space bar can stop being a play/pause shortcut while text is
    /// being typed — a modifier-free key equivalent is matched by the window before the field
    /// editor sees it, so leaving it attached would swallow every space the user typed.
    @State private var editingSegmentID: UUID?
    @FocusState private var isTitleFocused: Bool
    @State private var isEditingWebhook = false
    @State private var webhookDraft = ""
    private enum NavStripTab: String, CaseIterable, Identifiable {
        case chapters
        case bookmarks
        case highlights
        var id: String { rawValue }
    }

    @State private var isReplacing = false
    /// Which suspect transition the "다음으로 이동" button last landed on, so it cycles.
    @State private var focusedSuspect: Int?
    @State private var dismissedSuspectRecordingID: UUID?
    @State private var activeNavTab: NavStripTab = .chapters
    /// Set to ask the transcript to scroll somewhere the playhead did not choose.
    @State private var scrollTarget: UUID?
    @State private var replaceDraft = ""
    @State private var isManagingSpeakers = false
    @State private var isShowingInsights = false
    @State private var isTrimmingAudio = false
    @State private var isShowingRedactedExport = false
    @State private var showsHighlightsOnly = false
    @State private var isFindingInTranscript = false
    @State private var inTranscriptQuery = ""
    @State private var activeFindMatchIndex = 0
    @State private var filteredSpeakerID: String? = nil
    @State private var isEnrollingVoiceprint = false
    @State private var isAddingTag = false
    @State private var newTagDraft = ""
    @FocusState private var isTranscriptFindFocused: Bool
    @FocusState private var isReplaceFieldFocused: Bool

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
                if isFindingInTranscript {
                    unifiedFindReplaceBar
                    Divider()
                }
                if let speakerID = filteredSpeakerID {
                    speakerFilterBar(speakerID: speakerID)
                    Divider()
                }
                // Below the warnings and above the words: it is not an error, it is a way
                // through the transcript, and it belongs where someone is about to start
                // reading. Absent entirely when there is nothing to walk or dismissed.
                let suspects = suspectTransitions
                if !suspects.isEmpty && dismissedSuspectRecordingID != recording.id {
                    suspectBar(suspects)
                    Divider()
                }
                if !availableNavTabs.isEmpty {
                    transcriptNavigationStrip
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
                aiPanelResizeHandle
                IntelligencePanel(
                    model: model,
                    intelligence: intelligence,
                    recording: recording,
                    width: CGFloat(min(540, max(280, aiPanelWidth))),
                    activeTranslationID: activeTranslation?.languageIdentifier,
                    onSeekToTimestamp: { seconds in
                        Task { await jumpToTimestamp(seconds) }
                    },
                    onSelectTranslation: { langID in
                        selectedTranslationID = langID
                    },
                    onToast: { message in
                        windowState.showToast(message, systemImage: "checklist.checked", tint: .green)
                    })
            }
        }
        .background {
            if !recording.segments.isEmpty {
                Button("") {
                    openFindBar(showReplace: true)
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .toolbar {
            if model.canUndo(for: recording) || model.canRedo(for: recording) {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.undoTranscriptEdit(for: recording) }
                    } label: {
                        Label(L10n.tr("undo.transcript"), systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!model.canUndo(for: recording) || model.phase.isBusy)
                    .help(L10n.tr("undo.transcript.help"))
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.redoTranscriptEdit(for: recording) }
                    } label: {
                        Label(L10n.tr("redo.transcript"), systemImage: "arrow.uturn.forward")
                    }
                    .disabled(!model.canRedo(for: recording) || model.phase.isBusy)
                    .help(L10n.tr("redo.transcript.help"))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if isFindingInTranscript && !isReplacing {
                        closeFindBar()
                    } else {
                        openFindBar(showReplace: false)
                    }
                } label: {
                    Label(L10n.tr("find.button"), systemImage: "magnifyingglass")
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(recording.segments.isEmpty)
                .help(L10n.tr("find.button.help"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    windowState.toggleFocusMode(showsAIPanel: $showsAIPanel)
                } label: {
                    Label(
                        windowState.isFocusMode
                            ? L10n.tr("focusMode.exit") : L10n.tr("focusMode.enter"),
                        systemImage: windowState.isFocusMode
                            ? "arrow.down.right.and.arrow.up.left" : "viewfinder"
                    )
                }
                .help(L10n.tr("focusMode.help"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsAIPanel.toggle()
                } label: {
                    Label(L10n.tr("AI 패널"), systemImage: "sparkles")
                }
                .help(showsAIPanel ? L10n.tr("AI 패널 숨기기") : L10n.tr("AI 패널 보기"))
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        copyForSlack()
                    } label: {
                        Label(L10n.tr("share.slack.copy"), systemImage: "number.square")
                    }
                    Button {
                        openFollowUpEmail()
                    } label: {
                        Label(L10n.tr("share.email.open"), systemImage: "envelope")
                    }
                    Button {
                        isShowingRedactedExport = true
                    } label: {
                        Label(L10n.tr("redact.exportMenu"), systemImage: "eye.slash")
                    }
                    if !recording.highlightedSegments.isEmpty {
                        Button {
                            copyHighlights()
                        } label: {
                            Label(L10n.tr("highlight.copyOnly"), systemImage: "highlighter")
                        }
                    }
                    if recording.microphoneTrackFilename != nil
                        || recording.systemTrackFilename != nil
                    {
                        Button {
                            player.stop()
                            isTrimmingAudio = true
                        } label: {
                            Label(L10n.tr("trim.menu"), systemImage: "scissors")
                        }
                        .disabled(model.phase.isBusy || recording.duration < 2)
                    }
                    Divider()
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
                        model.hasObsidianVault
                            ? L10n.tr("Obsidian 볼트로 보내기") : L10n.tr("Obsidian 볼트 지정…")
                    ) {
                        sendToObsidian()
                    }
                    Button(model.hasWebhook ? L10n.tr("웹훅으로 보내기") : L10n.tr("웹훅 주소 설정…")) {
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
                    Label(L10n.tr("내보내기"), systemImage: "square.and.arrow.up")
                }
                .disabled(recording.segments.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        openFindBar(showReplace: true)
                    } label: {
                        Label(L10n.tr("찾아 바꾸기"), systemImage: "text.magnifyingglass")
                    }
                    .disabled(recording.segments.isEmpty)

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
                        Label(L10n.tr("텍스트 크기"), systemImage: "textformat.size")
                    }

                    Divider()

                    Button {
                        Task { await model.undoTranscriptEdit(for: recording) }
                    } label: {
                        Label(L10n.tr("undo.transcript"), systemImage: "arrow.uturn.backward")
                    }
                    .disabled(!model.canUndo(for: recording) || model.phase.isBusy)

                    Button {
                        Task { await model.redoTranscriptEdit(for: recording) }
                    } label: {
                        Label(L10n.tr("redo.transcript"), systemImage: "arrow.uturn.forward")
                    }
                    .disabled(!model.canRedo(for: recording) || model.phase.isBusy)

                    Divider()

                    Button {
                        windowState.isConfirmingReprocess = true
                    } label: {
                        Label(L10n.tr("다시 처리"), systemImage: "arrow.clockwise")
                    }
                    .disabled(model.phase.isBusy)
                } label: {
                    Label(L10n.tr("toolbar.more"), systemImage: "ellipsis.circle")
                }
                .help(L10n.tr("toolbar.more"))
            }
        }
        .sheet(isPresented: $isTrimmingAudio) {
            AudioTrimSheet(model: model, recording: recording) {
                showShareFeedback(L10n.tr("trim.completedToast"))
            }
        }
        .sheet(isPresented: $isShowingRedactedExport) {
            RedactedExportSheet(recording: recording) {
                showShareFeedback(L10n.tr("redact.copiedToast"))
            }
        }
        // The reprocess confirm lives in `ContentView`, shared with the Record menu.
        .sheet(isPresented: $isEditingWebhook) {
            WebhookSettingsSheet(current: model.webhookURL) { url in
                model.setWebhookURL(url)
                Task {
                    if await model.sendToWebhook(recording) {
                        windowState.showToast(L10n.tr("웹훅으로 보냈습니다."))
                    }
                }
            }
        }
        .onAppear {
            draftTitle = recording.title
            installPlaybackKeyMonitor()
        }
        .onChange(of: showsAIPanel) { _, isVisible in
            windowState.aiPanelVisibilityChanged(isVisible: isVisible)
        }
        .onChange(of: recording.id) {
            draftTitle = recording.title
            showsHighlightsOnly = false
            filteredSpeakerID = nil
            selectedTranslationID = nil
            closeFindBar()
            focusedSuspect = nil
            player.stop()
        }
        .onDisappear {
            playbackKeyMonitor.stop()
            player.stop()
        }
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
                L10n.tr("참석자가 바뀐 %d곳이 문장 중간에서 끊깁니다", suspects.count),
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
            Button(L10n.tr("다음으로 이동")) {
                let next = focusedSuspect.map { ($0 + 1) % suspects.count } ?? 0
                focusedSuspect = next
                scrollTarget = suspects[next].segmentID
            }
            .font(.caption)

            Button {
                dismissedSuspectRecordingID = recording.id
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("suspectBar.dismiss"))
            .accessibilityLabel(L10n.tr("suspectBar.dismiss"))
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
                    Picker(L10n.tr("참석자 수"), selection: $model.expectedSpeakers) {
                        Text(L10n.tr("자동")).tag(0)
                        ForEach(2...12, id: \.self) { count in
                            Text(L10n.tr("%d명", count)).tag(count)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 110)

                    // Disabled on 자동 because that is the setting that produced this banner:
                    // re-running unchanged would spend minutes reaching the same result.
                    Button(L10n.tr("다시 처리")) { windowState.isConfirmingReprocess = true }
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
                TextField(L10n.tr("제목"), text: $draftTitle)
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
                .help(recording.pinned ? L10n.tr("고정 해제") : L10n.tr("상단에 고정"))
                .accessibilityLabel(recording.pinned ? L10n.tr("고정 해제") : L10n.tr("상단에 고정"))
            }

            SpeakerFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                HStack(spacing: 6) {
                    Text(recording.createdAt, format: .dateTime.year().month().day().hour().minute())
                        .lineLimit(1)
                    Text("·")
                    Text(durationText)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)

                if !recording.speakers.isEmpty {
                    Button {
                        isManagingSpeakers.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "person.2")
                                .font(.caption)
                            Text(L10n.tr("참석자 %d명", recording.speakers.count))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.quaternary.opacity(0.45), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("참석자 이름 수정 및 합치기"))
                    .popover(isPresented: $isManagingSpeakers, arrowEdge: .bottom) {
                        speakerManagerPopover
                    }
                }

                if !recording.segments.isEmpty {
                    Button {
                        isShowingInsights.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chart.bar.xaxis")
                                .font(.caption)
                            Text(L10n.tr("insights.button"))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.quaternary.opacity(0.45), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("insights.button.help"))
                    .popover(isPresented: $isShowingInsights, arrowEdge: .bottom) {
                        meetingInsightsPopover
                    }
                }

                if let translations = recording.translations, !translations.isEmpty {
                    translationViewMenu(translations)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            tagStrip

            if !recording.speakers.isEmpty, recording.speakers.count < 4 {
                speakerLegend
            }

            if isEnrollingVoiceprint {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.tr("음성 프로필 추출 중…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                        .help(L10n.tr("%@ 태그 제거", tag))
                        .accessibilityLabel(L10n.tr("%@ 태그 제거", tag))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.45), in: .capsule)
                }

                Button {
                    newTagDraft = ""
                    isAddingTag.toggle()
                } label: {
                    Label(
                        recording.tagList.isEmpty ? L10n.tr("태그 추가") : L10n.tr("추가"),
                        systemImage: "tag"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.quaternary.opacity(0.28), in: .capsule)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("이 녹음에 태그 추가"))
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
            Text(L10n.tr("태그 추가"))
                .font(.headline)

            HStack(spacing: 6) {
                TextField(L10n.tr("예: 스프린트, 1on1"), text: $newTagDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitNewTag)
                Button(L10n.tr("추가"), action: commitNewTag)
                    .disabled(Recording.normalizedTag(newTagDraft) == nil)
            }

            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("기존 태그"))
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

    /// Docked 2-row slim mini player bar for the loaded track.
    ///
    /// Row 1 gives the waveform scrubber full horizontal breathing room even when both the sidebar
    /// and AI panel are open. Row 2 balances track/loop controls (leading), transport (center),
    /// and utilities (trailing).
    private var miniPlayerBar: some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                Text(timecode(player.currentTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .trailing)

                WaveformSeekBar(
                    samples: player.waveform,
                    progress: player.duration > 0 ? player.currentTime / player.duration : 0,
                    bookmarkFractions: player.duration > 0
                        ? recording.bookmarkList.map { min(max($0.time / player.duration, 0), 1) }
                        : [],
                    loopStartFraction: player.duration > 0
                        ? player.loopStart.map { min(max($0 / player.duration, 0), 1) } : nil,
                    loopEndFraction: player.duration > 0
                        ? player.loopEnd.map { min(max($0 / player.duration, 0), 1) } : nil,
                    onSeek: { fraction in
                        player.seek(to: fraction * player.duration)
                    })

                Text(timecode(player.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 36, alignment: .leading)
            }

            HStack(spacing: 8) {
                // Leading: track mix selector + A-B loop pill
                HStack(spacing: 6) {
                    if player.hasDualTracks {
                        Button {
                            player.cycleMixMode()
                        } label: {
                            Label(player.mixMode.shortLabel, systemImage: player.mixMode.systemImage)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(
                                    player.mixMode == .both ? Color.accentColor : Color.secondary
                                )
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.quaternary.opacity(0.5), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("playback.mixMode.help"))
                    } else {
                        Text(player.track == .microphone ? L10n.tr("내 마이크") : L10n.tr("상대 오디오"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Button {
                        player.toggleABLoop()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "repeat")
                                .font(.caption2.weight(.semibold))
                            if let start = player.loopStart {
                                if let end = player.loopEnd {
                                    Text("\(timecode(start))–\(timecode(end))")
                                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                } else {
                                    Text("A \(timecode(start))")
                                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                }
                            } else {
                                Text("A-B")
                                    .font(.system(size: 9, weight: .medium))
                            }
                        }
                        .foregroundStyle(player.loopStart != nil ? Color.white : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            player.loopEnd != nil
                                ? AnyShapeStyle(Color.purple)
                                : (player.loopStart != nil
                                    ? AnyShapeStyle(Color.purple.opacity(0.65))
                                    : AnyShapeStyle(.quaternary.opacity(0.5))),
                            in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("playback.abLoop.help"))
                }

                Spacer(minLength: 4)

                // Center: primary transport controls
                HStack(spacing: 10) {
                    Button {
                        skip(forward: false)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.caption)
                    }
                    .help(L10n.tr("이전 발언"))
                    .accessibilityLabel(L10n.tr("이전 발언"))

                    Button {
                        player.seekRelative(-5)
                    } label: {
                        Image(systemName: "gobackward.5")
                            .font(.callout)
                    }
                    .help(L10n.tr("5초 뒤로 (←)"))
                    .accessibilityLabel(L10n.tr("5초 뒤로"))

                    Button {
                        player.toggle()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Color.accentColor, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(player.isPlaying ? L10n.tr("일시정지 (스페이스)") : L10n.tr("재생 (스페이스)"))
                    .accessibilityLabel(player.isPlaying ? L10n.tr("일시정지") : L10n.tr("재생"))

                    Button {
                        player.seekRelative(5)
                    } label: {
                        Image(systemName: "goforward.5")
                            .font(.callout)
                    }
                    .help(L10n.tr("5초 앞으로 (→)"))
                    .accessibilityLabel(L10n.tr("5초 앞으로"))

                    Button {
                        skip(forward: true)
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.caption)
                    }
                    .help(L10n.tr("다음 발언"))
                    .accessibilityLabel(L10n.tr("다음 발언"))
                }

                Spacer(minLength: 4)

                // Trailing: bookmark, skip silence, playback speed, close
                HStack(spacing: 7) {
                    Button {
                        Task { await model.addBookmark(at: player.currentTime, to: recording) }
                    } label: {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("현재 재생 위치에 북마크 추가"))
                    .accessibilityLabel(L10n.tr("현재 재생 위치에 북마크 추가"))

                    Button {
                        player.skipsSilence.toggle()
                    } label: {
                        Image(systemName: "forward.frame")
                            .font(.caption)
                            .foregroundStyle(player.skipsSilence ? Color.white : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                player.skipsSilence
                                    ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(.quaternary.opacity(0.5)),
                                in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(
                        player.skipsSilence
                            ? L10n.tr("무음 구간 건너뛰기 켜짐") : L10n.tr("무음 구간 건너뛰기"))
                    .accessibilityLabel(L10n.tr("무음 구간 건너뛰기"))

                    Button {
                        player.cycleRate()
                    } label: {
                        Text(player.rateLabel)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.quaternary.opacity(0.5), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("재생 속도 변경 (1x · 1.25x · 1.5x · 2x)"))

                    Button {
                        player.stop()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("재생 닫기"))
                    .accessibilityLabel(L10n.tr("재생 닫기"))
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private var isTypingText: Bool {
        isTitleFocused || editingSegmentID != nil || isReplacing || isFindingInTranscript
            || isAddingTag
    }

    /// Installs a responder-aware keyDown monitor for Space / ← / → playback shortcuts.
    ///
    /// SwiftUI's bare `.keyboardShortcut(.space, modifiers: [])` fires even when the user is
    /// typing inside sibling views (`IntelligencePanel`'s memo/AI prompt, sidebar search, or
    /// speaker name fields). Inspecting `NSApp.keyWindow?.firstResponder` dynamically at key-press
    /// time ensures text entry anywhere in the window is never hijacked by playback controls.
    private func installPlaybackKeyMonitor() {
        playbackKeyMonitor.start { keyCode, modifiers in
            guard player.track != nil, player.duration > 0 else { return false }
            guard let keyWindow = NSApp.keyWindow, keyWindow.attachedSheet == nil else {
                return false
            }
            guard modifiers.intersection([.command, .control, .option, .shift]).isEmpty else {
                return false
            }
            if isTypingText || PlaybackKeyMonitor.isTextInputResponder(keyWindow.firstResponder) {
                return false
            }
            switch keyCode {
            case 49:  // Space
                player.toggle()
                return true
            case 123:  // Left Arrow
                player.seekRelative(-5)
                return true
            case 124:  // Right Arrow
                player.seekRelative(5)
                return true
            default:
                return false
            }
        }
    }

    private var inTranscriptMatchIDs: [UUID] {
        let q = inTranscriptQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let translation = activeTranslation
        return recording.segments.compactMap { seg in
            if seg.text.localizedCaseInsensitiveContains(q) { return seg.id }
            if let tr = translation, tr.hasText(for: seg),
                tr.text(for: seg).localizedCaseInsensitiveContains(q)
            {
                return seg.id
            }
            return nil
        }
    }

    private func openFindBar(showReplace: Bool) {
        isFindingInTranscript = true
        if showReplace {
            isReplacing = true
            if inTranscriptQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isTranscriptFindFocused = true
            } else {
                isReplaceFieldFocused = true
            }
        } else {
            isTranscriptFindFocused = true
        }
    }

    private func closeFindBar() {
        isFindingInTranscript = false
        isReplacing = false
        inTranscriptQuery = ""
        replaceDraft = ""
        activeFindMatchIndex = 0
    }

    /// Unified in-transcript Find & Replace bar (`⌘F` for Find, `⇧⌘F` or disclosure chevron to
    /// expand Replace inline) — replaces two redundant bars with one shared query field.
    private var unifiedFindReplaceBar: some View {
        let matches = inTranscriptMatchIDs
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isReplacing.toggle()
                    }
                    if isReplacing && !inTranscriptQuery.isEmpty {
                        isReplaceFieldFocused = true
                    }
                } label: {
                    Image(systemName: isReplacing ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("find.toggleReplace"))
                .accessibilityLabel(L10n.tr("find.toggleReplace"))

                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField(L10n.tr("find.placeholder"), text: $inTranscriptQuery)
                    .textFieldStyle(.roundedBorder)
                    .focused($isTranscriptFindFocused)
                    .frame(maxWidth: 260)
                    .onChange(of: inTranscriptQuery) { _, _ in
                        activeFindMatchIndex = 0
                        if let first = inTranscriptMatchIDs.first {
                            scrollTarget = first
                        }
                    }
                    .onSubmit {
                        jumpToFindMatch(delta: 1)
                    }

                if !inTranscriptQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(
                        matches.isEmpty
                            ? L10n.tr("find.noMatches")
                            : "\(min(activeFindMatchIndex + 1, matches.count))/\(matches.count)"
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Button {
                    jumpToFindMatch(delta: -1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(matches.isEmpty)
                .help(L10n.tr("find.prev"))

                Button {
                    jumpToFindMatch(delta: 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut("g", modifiers: .command)
                .disabled(matches.isEmpty)
                .help(L10n.tr("find.next"))

                Spacer(minLength: 0)

                Button {
                    closeFindBar()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .help(L10n.tr("닫기"))
            }

            if isReplacing {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 16, height: 1)

                    Image(systemName: "arrow.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    TextField(L10n.tr("바꿀 낱말 (비우면 삭제)"), text: $replaceDraft)
                        .textFieldStyle(.roundedBorder)
                        .focused($isReplaceFieldFocused)
                        .frame(maxWidth: 260)
                        .onSubmit(replaceAll)

                    Button(L10n.tr("%d곳 바꾸기", matchCount), action: replaceAll)
                        .controlSize(.small)
                        .disabled(matchCount == 0)

                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.25))
    }

    private func jumpToFindMatch(delta: Int) {
        let matches = inTranscriptMatchIDs
        guard !matches.isEmpty else { return }
        let count = matches.count
        activeFindMatchIndex = ((activeFindMatchIndex + delta) % count + count) % count
        scrollTarget = matches[activeFindMatchIndex]
    }

    private func speakerFilterBar(speakerID: String) -> some View {
        let name = recording.displayName(forSpeakerID: speakerID)
        let count = recording.segments.filter { $0.speakerID == speakerID }.count
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            Text(L10n.tr("speaker.filter.active", name, count))
                .font(.caption.weight(.medium))
            Spacer(minLength: 0)
            Button(L10n.tr("highlight.showAll")) {
                filteredSpeakerID = nil
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08))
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
        model.matchCount(for: inTranscriptQuery, in: recording)
    }

    private func replaceAll() {
        let search = inTranscriptQuery
        let replacement = replaceDraft
        guard model.matchCount(for: search, in: recording) > 0 else { return }
        Task {
            await model.replaceAll(search, with: replacement, in: recording)
            inTranscriptQuery = ""
            replaceDraft = ""
            activeFindMatchIndex = 0
            isTranscriptFindFocused = true
        }
    }

    /// Moves the playhead to the neighbouring segment on the active track (or across both tracks
    /// when dual-track mix mode is active).
    private func skip(forward: Bool) {
        guard player.isLoaded else { return }
        let target =
            forward
            ? PlaybackCursor.segment(
                after: player.currentTime, in: recording.segments, track: player.activeCursorTrack)
            : PlaybackCursor.segment(
                before: player.currentTime, in: recording.segments, track: player.activeCursorTrack)
        guard let target else { return }
        player.seek(to: target.range.start)
    }

    /// The segment currently being heard, if any — `nil` while paused, so a stopped transcript
    /// does not sit with one line lit as though it were still playing.
    private var activeSegmentID: UUID? {
        guard player.isPlaying, player.isLoaded else { return nil }
        return PlaybackCursor.activeSegment(
            in: recording.segments, track: player.activeCursorTrack, at: player.currentTime)?.id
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

    /// Calendar attendees stored on the recording that haven't been assigned to a speaker yet.
    private var unusedSuggestedSpeakers: [String] {
        guard let suggested = recording.suggestedSpeakers, !suggested.isEmpty else { return [] }
        let existingNames = Set(
            recording.speakers.map { $0.displayName.lowercased() })
        return suggested.filter { !existingNames.contains($0.lowercased()) }
    }

    /// Speaker names are editable in place. For an in-person recording this is the only way
    /// the transcript can gain a "나" — the diarizer separates the voices in a shared room but
    /// cannot know which one is the person holding the Mac.
    private var speakerLegend: some View {
        let suggested = unusedSuggestedSpeakers
        return SpeakerFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(recording.speakers) { speaker in
                speakerField(for: speaker, suggested: suggested)
            }
        }
        .help(L10n.tr("speaker.legend.help"))
    }

    private func speakerField(for speaker: Speaker, suggested: [String]) -> some View {
        let hasAudioForSpeaker =
            speaker.embedding != nil
            || (speaker.track == .microphone
                ? recording.microphoneTrackFilename != nil
                : recording.systemTrackFilename != nil)
        let isEnrolled = model.voiceprints.profile(named: speaker.displayName) != nil
        return SpeakerNameField(
            speaker: speaker,
            mergeTargets: recording.speakers.filter { $0.id != speaker.id },
            suggestedNames: suggested,
            canEnrollVoiceprint: hasAudioForSpeaker,
            isVoiceprintEnrolled: isEnrolled,
            isFiltered: filteredSpeakerID == speaker.id,
            onToggleFilter: {
                filteredSpeakerID = (filteredSpeakerID == speaker.id) ? nil : speaker.id
            },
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
            },
            onEnrollVoiceprint: { name in
                Task {
                    isEnrollingVoiceprint = (speaker.embedding == nil)
                    defer { isEnrollingVoiceprint = false }
                    if name != speaker.displayName {
                        await model.renameSpeaker(withID: speaker.id, in: recording, to: name)
                    }
                    let currentRecording =
                        model.recordings.first(where: { $0.id == recording.id }) ?? recording
                    if await model.enrollVoiceprint(
                        for: speaker, in: currentRecording, named: name)
                    {
                        showVoiceprintFeedback(L10n.tr("voiceprint.enrolled.toast", name))
                    } else {
                        showVoiceprintFeedback(L10n.tr("voiceprint.tooShort.toast"))
                    }
                }
            })
    }

    private func showVoiceprintFeedback(_ message: String) {
        windowState.showToast(message, systemImage: "person.wave.2", tint: .accentColor)
    }

    private var meetingInsightsPopover: some View {
        let insights = MeetingInsights.analyze(recording)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.tr("insights.title"), systemImage: "chart.bar.xaxis")
                    .font(.headline)
                Spacer()
                Text(L10n.tr("insights.speakingDensity", Int((insights.speakingRatio * 100).rounded())))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.5), in: .capsule)
            }

            if !insights.speakers.isEmpty {
                talkRatioBar(for: insights.speakers)
                    .frame(height: 12)
                    .clipShape(Capsule())

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(insights.speakers) { stat in
                            insightSpeakerRow(stat)
                        }
                    }
                }
                .frame(maxHeight: 240)
            }

            Divider()

            HStack(spacing: 12) {
                insightMetric(
                    label: L10n.tr("insights.metric.spoken"),
                    value: shortDuration(insights.totalSpokenDuration))
                insightMetric(
                    label: L10n.tr("insights.metric.turns"),
                    value: L10n.tr("insights.turnsCount", insights.totalTurns))
                insightMetric(
                    label: L10n.tr("insights.metric.words"),
                    value: "\(insights.totalWords)")
            }

            if insights.averageWordsPerMinute > 0 || insights.totalFillerWords > 0
                || insights.overlapCount > 0
            {
                HStack(spacing: 12) {
                    if insights.averageWordsPerMinute > 0 {
                        insightMetric(
                            label: L10n.tr("insights.metric.pace"),
                            value: L10n.tr(
                                "insights.wpm", Int(insights.averageWordsPerMinute.rounded())))
                    }
                    insightMetric(
                        label: L10n.tr("insights.metric.fillers"),
                        value: L10n.tr("insights.countTimes", insights.totalFillerWords))
                    insightMetric(
                        label: L10n.tr("insights.metric.overlaps"),
                        value: L10n.tr("insights.countTimes", insights.overlapCount))
                }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func talkRatioBar(for stats: [SpeakerTalkStats]) -> some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(stats) { stat in
                    let width = max(4, geo.size.width * CGFloat(stat.share))
                    Rectangle()
                        .fill(SpeakerPalette.color(for: stat.colorIndex))
                        .frame(width: width)
                }
            }
        }
    }

    private func insightSpeakerRow(_ stat: SpeakerTalkStats) -> some View {
        let pct = Int((stat.share * 100).rounded())
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(SpeakerPalette.color(for: stat.colorIndex))
                    .frame(width: 8, height: 8)
                Text(stat.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text("\(pct)%")
                    .font(.callout.weight(.semibold).monospacedDigit())
                Text(shortDuration(stat.spokenDuration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            HStack(spacing: 6) {
                Text(L10n.tr("insights.turnsCount", stat.turnCount))
                Text("·")
                Text(L10n.tr("insights.avgTurn", shortDuration(stat.averageTurnDuration)))
                if stat.wordsPerMinute > 0 {
                    Text("·")
                    Text(L10n.tr("insights.wpm", Int(stat.wordsPerMinute.rounded())))
                }
                if stat.fillerWordCount > 0 {
                    Text("·")
                    Text(L10n.tr("insights.fillersShort", stat.fillerWordCount))
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.leading, 14)
        }
    }

    private func insightMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shortDuration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        if mins == 0 { return L10n.tr("insights.secondsShort", secs) }
        return String(format: "%d:%02d", mins, secs)
    }

    private var speakerManagerPopover: some View {
        let suggested = unusedSuggestedSpeakers
        let insights = MeetingInsights.analyze(recording)
        let hasMatchableEmbeddings = recording.speakers.contains {
            $0.id != Speaker.localUserID && $0.embedding != nil
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("참석자 관리 (%d명)", recording.speakers.count))
                .font(.headline)
            if insights.speakers.count >= 2 {
                talkRatioBar(for: insights.speakers)
                    .frame(height: 8)
                    .clipShape(Capsule())
            }
            Text(L10n.tr("speaker.manager.hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recording.speakers) { speaker in
                        speakerField(for: speaker, suggested: suggested)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)

            if isEnrollingVoiceprint {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.tr("음성 프로필 추출 중…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !model.voiceprints.profiles.isEmpty && hasMatchableEmbeddings {
                Divider()
                Button {
                    Task {
                        let count = await model.applyVoiceprints(to: recording)
                        showVoiceprintFeedback(
                            count > 0
                                ? L10n.tr("voiceprint.matched.toast", count)
                                : L10n.tr("voiceprint.noMatch.toast"))
                    }
                } label: {
                    Label(L10n.tr("저장된 음성 프로필로 자동 매칭"), systemImage: "person.wave.2")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
            }

            if !suggested.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Label(L10n.tr("캘린더 참석자 추천"), systemImage: "calendar")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(suggested.joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(width: 270)
    }

    private var activeTranslation: TranslatedTranscript? {
        guard let selectedTranslationID else { return nil }
        return recording.translation(for: selectedTranslationID)
    }

    private var activeHighlightQuery: String {
        let local = inTranscriptQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activeFindMatchID: UUID? {
        let matches = inTranscriptMatchIDs
        guard !matches.isEmpty else { return nil }
        let idx = min(max(0, activeFindMatchIndex), matches.count - 1)
        return matches[idx]
    }

    private var aiPanelResizeHandle: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1)
        }
        .frame(width: 6)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = aiPanelDragStartWidth ?? aiPanelWidth
                    if aiPanelDragStartWidth == nil { aiPanelDragStartWidth = start }
                    let proposed = start - value.translation.width
                    aiPanelWidth = min(540, max(280, proposed))
                }
                .onEnded { _ in
                    aiPanelDragStartWidth = nil
                }
        )
    }

    private func translationViewMenu(_ translations: [TranslatedTranscript]) -> some View {
        let current = activeTranslation
        return Menu {
            Button {
                selectedTranslationID = nil
            } label: {
                if current == nil {
                    Label(L10n.tr("translation.view.original"), systemImage: "checkmark")
                } else {
                    Text(L10n.tr("translation.view.original"))
                }
            }
            Divider()
            ForEach(translations) { translation in
                Button {
                    selectedTranslationID = translation.languageIdentifier
                } label: {
                    if current?.languageIdentifier == translation.languageIdentifier {
                        Label(translation.displayName, systemImage: "checkmark")
                    } else {
                        Text(translation.displayName)
                    }
                }
            }
            if current != nil {
                Divider()
                Button {
                    showsOriginalWithTranslation = true
                } label: {
                    if showsOriginalWithTranslation {
                        Label(L10n.tr("translation.view.bilingual"), systemImage: "checkmark")
                    } else {
                        Text(L10n.tr("translation.view.bilingual"))
                    }
                }
                Button {
                    showsOriginalWithTranslation = false
                } label: {
                    if !showsOriginalWithTranslation {
                        Label(L10n.tr("translation.view.only"), systemImage: "checkmark")
                    } else {
                        Text(L10n.tr("translation.view.only"))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "character.bubble")
                    .font(.caption)
                Text(current?.displayName ?? L10n.tr("translation.view.original"))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(current != nil ? Color.accentColor : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(
                current != nil
                    ? AnyShapeStyle(Color.accentColor.opacity(0.14))
                    : AnyShapeStyle(.quaternary.opacity(0.45)),
                in: .capsule)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L10n.tr("translation.view.help"))
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcript: some View {
        if recording.segments.isEmpty {
            // The reason is worked out at transcription time and stored. Without it this said
            // only that there was nothing, which reads as a broken app when the actual cause —
            // a clip below the engine's floor, a muted microphone — is specific and fixable.
            ContentUnavailableView(
                L10n.tr("전사된 내용이 없습니다"),
                systemImage: "text.badge.xmark",
                description: Text(
                    recording.emptyTranscriptReason?.message
                        ?? L10n.tr("transcript.empty.fallback")))
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    let highlighted = model.matchingSegmentIDs(in: recording)
                        .union(Set(inTranscriptMatchIDs))
                    let active = activeSegmentID
                    let visibleEntries: [(Int, TranscriptSegment)] =
                        Array(recording.segments.enumerated()).filter { _, segment in
                            if showsHighlightsOnly && segment.highlight == nil { return false }
                            if let speakerID = filteredSpeakerID, segment.speakerID != speakerID {
                                return false
                            }
                            return true
                        }
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(visibleEntries, id: \.1.id) { index, segment in
                            segmentRow(
                                at: index,
                                segment: segment,
                                highlighted: highlighted,
                                active: active)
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

    private var availableNavTabs: [NavStripTab] {
        var tabs: [NavStripTab] = []
        if !recording.chapterList.isEmpty { tabs.append(.chapters) }
        if !recording.bookmarkList.isEmpty { tabs.append(.bookmarks) }
        if !recording.highlightedSegments.isEmpty { tabs.append(.highlights) }
        return tabs
    }

    private var resolvedNavTab: NavStripTab {
        if availableNavTabs.contains(activeNavTab) { return activeNavTab }
        return availableNavTabs.first ?? .chapters
    }

    /// Unified horizontal navigation strip consolidating chapters, bookmarks, and highlights into
    /// a single compact bar instead of stacking three separate colored banners above the transcript.
    private var transcriptNavigationStrip: some View {
        let tabs = availableNavTabs
        let current = resolvedNavTab
        return VStack(alignment: .leading, spacing: 5) {
            if tabs.count > 1 {
                HStack(spacing: 6) {
                    ForEach(tabs) { tab in
                        navTabButton(tab, selected: tab == current)
                    }
                    Spacer(minLength: 0)
                    if showsHighlightsOnly && current != .highlights {
                        Button(L10n.tr("highlight.showAll")) {
                            showsHighlightsOnly = false
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                }
                .padding(.horizontal, 16)
            }

            switch current {
            case .chapters:
                chapterChipsRow(showsLeadingLabel: tabs.count == 1)
            case .bookmarks:
                bookmarkChipsRow(showsLeadingLabel: tabs.count == 1)
            case .highlights:
                highlightControlsRow
            }
        }
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.14))
    }

    private func navTabButton(_ tab: NavStripTab, selected: Bool) -> some View {
        let (title, icon, tint): (String, String, Color) = switch tab {
        case .chapters:
            ("\(L10n.tr("챕터")) (\(recording.chapterList.count))", "list.bullet.indent", .accentColor)
        case .bookmarks:
            ("\(L10n.tr("북마크")) (\(recording.bookmarkList.count))", "bookmark.fill", .orange)
        case .highlights:
            (
                "\(L10n.tr("navStrip.highlights")) (\(recording.highlightedSegments.count))",
                "highlighter",
                .orange
            )
        }
        return Button {
            activeNavTab = tab
        } label: {
            Label(title, systemImage: icon)
                .font(.caption2.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    selected
                        ? AnyShapeStyle(tint)
                        : AnyShapeStyle(.quaternary.opacity(0.45)),
                    in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func chapterChipsRow(showsLeadingLabel: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if showsLeadingLabel {
                    Label(L10n.tr("챕터"), systemImage: "list.bullet.indent")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                ForEach(recording.chapterList) { chapter in
                    Button {
                        Task { await jumpToTimestamp(chapter.startTime) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(timecode(chapter.startTime))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                            Text(chapter.title)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.quaternary.opacity(0.45), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func bookmarkChipsRow(showsLeadingLabel: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if showsLeadingLabel {
                    Label(L10n.tr("북마크"), systemImage: "bookmark.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                ForEach(recording.bookmarkList) { bm in
                    HStack(spacing: 4) {
                        Button {
                            Task { await jumpToTimestamp(bm.time) }
                        } label: {
                            HStack(spacing: 4) {
                                Text(timecode(bm.time))
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.orange)
                                if let note = bm.note {
                                    Text(note)
                                        .font(.caption2)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Button {
                            Task { await model.deleteBookmark(withID: bm.id, from: recording) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("북마크 삭제"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.12), in: .capsule)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var highlightControlsRow: some View {
        let count = recording.highlightedSegments.count
        return HStack(spacing: 8) {
            Button {
                showsHighlightsOnly.toggle()
            } label: {
                Label(
                    L10n.tr("highlight.strip.count", count),
                    systemImage: "highlighter"
                )
                .font(.caption2.weight(.semibold))
                .foregroundStyle(showsHighlightsOnly ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    showsHighlightsOnly
                        ? AnyShapeStyle(Color.accentColor)
                        : AnyShapeStyle(Color.yellow.opacity(0.28)),
                    in: .capsule)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("highlight.filter.help"))

            if showsHighlightsOnly {
                Button(L10n.tr("highlight.showAll")) {
                    showsHighlightsOnly = false
                }
                .buttonStyle(.link)
                .font(.caption2)
            }

            Spacer()

            Button {
                copyHighlights()
            } label: {
                Label(L10n.tr("highlight.copyOnly"), systemImage: "doc.on.doc")
                    .font(.caption2.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 16)
    }

    private func play(_ segment: TranscriptSegment) async {
        let micURL = await model.trackURL(for: recording, track: .microphone)
        let sysURL = await model.trackURL(for: recording, track: .system)
        guard micURL != nil || sysURL != nil else { return }
        player.play(
            micURL: micURL,
            systemURL: sysURL,
            preferredTrack: segment.track,
            from: segment.range.start,
            segments: recording.segments)
    }

    private func segmentRow(
        at index: Int,
        segment: TranscriptSegment,
        highlighted: Set<UUID>,
        active: UUID?
    ) -> some View {
        let canSplitAtPlayhead =
            player.isPlaying
            && (player.activeCursorTrack == nil || player.activeCursorTrack == segment.track)
            && player.currentTime > segment.range.start
            && player.currentTime < segment.range.end
            && segment.text.count >= 2

        let splitAtCurrentTime: (() -> Void)? = canSplitAtPlayhead ? {
            let splitTime = player.currentTime
            let fraction =
                (splitTime - segment.range.start) / (segment.range.end - segment.range.start)
            let charIndex = max(
                1,
                min(segment.text.count - 1, Int(round(Double(segment.text.count) * fraction))))
            let splitIdx = segment.text.index(segment.text.startIndex, offsetBy: charIndex)
            let prefix = String(segment.text[..<splitIdx])
            let suffix = String(segment.text[splitIdx...])
            Task {
                await model.splitSegment(
                    withID: segment.id, in: recording,
                    atTime: splitTime, prefixText: prefix, suffixText: suffix)
            }
        } : nil

        let mergeWithPrevious: (() -> Void)? =
            (index > 0 && recording.segments[index - 1].track == segment.track)
            ? {
                let prevID = recording.segments[index - 1].id
                Task {
                    await model.mergeSegments(
                        firstID: prevID, secondID: segment.id, in: recording)
                }
            }
            : nil

        let mergeWithNext: (() -> Void)? =
            (index + 1 < recording.segments.count
                && recording.segments[index + 1].track == segment.track)
            ? {
                let nextID = recording.segments[index + 1].id
                Task {
                    await model.mergeSegments(
                        firstID: segment.id, secondID: nextID, in: recording)
                }
            }
            : nil

        let translatedLine: String? = activeTranslation.flatMap { tr in
            tr.hasText(for: segment) ? tr.text(for: segment) : nil
        }

        return SegmentRow(
            segment: segment,
            speaker: recording.speaker(withID: segment.speakerID),
            fallbackName: recording.displayName(forSpeakerID: segment.speakerID),
            showsSpeaker: TranscriptGrouping.showsSpeaker(at: index, in: recording.segments),
            speakers: recording.speakers,
            isSearchHit: highlighted.contains(segment.id),
            isActiveSearchHit: activeFindMatchID == segment.id,
            searchQuery: activeHighlightQuery,
            translatedText: translatedLine,
            showsOriginalWithTranslation: showsOriginalWithTranslation,
            isPlaying: active == segment.id,
            bodyFont: transcriptBodyFont,
            onAssignSpeaker: { speakerID in
                Task {
                    await model.assignSpeaker(
                        withID: speakerID, toSegmentWithID: segment.id, in: recording)
                }
            },
            onAssignNewSpeaker: { name in
                Task {
                    await model.assignNewSpeaker(
                        named: name, toSegmentWithID: segment.id, in: recording)
                }
            },
            onEditingChanged: { editing in
                editingSegmentID = editing ? segment.id : nil
            },
            onPlay: { Task { await play(segment) } },
            onEdit: { newText in
                Task {
                    await model.updateSegment(withID: segment.id, in: recording, to: newText)
                }
            },
            onSplitAtCurrentTime: splitAtCurrentTime,
            onSplitAtTextOffset: { offset in
                Task {
                    await model.splitSegment(
                        withID: segment.id, in: recording, atCharacterOffset: offset)
                }
            },
            onMergeWithPrevious: mergeWithPrevious,
            onMergeWithNext: mergeWithNext,
            onHighlight: { color in
                Task {
                    await model.setHighlight(color, forSegmentWithID: segment.id, in: recording)
                    if showsHighlightsOnly && recording.highlightedSegments.count <= 1 && color == nil
                    {
                        showsHighlightsOnly = false
                    }
                }
            },
            onExportClip: {
                exportSegmentAudioClip(segment)
            })
    }

    /// Scrolls the transcript to the segment matching an AI citation timestamp and starts
    /// playback from that moment when the corresponding audio track is available.
    private func jumpToTimestamp(_ seconds: TimeInterval) async {
        let clamped = max(0, min(seconds, recording.duration > 0 ? recording.duration : seconds))
        let micURL = await model.trackURL(for: recording, track: .microphone)
        let sysURL = await model.trackURL(for: recording, track: .system)
        if let segment = NoteTimestamps.targetSegment(in: recording, at: clamped) {
            scrollTarget = segment.id
            if micURL != nil || sysURL != nil {
                player.play(
                    micURL: micURL,
                    systemURL: sysURL,
                    preferredTrack: segment.track,
                    from: clamped,
                    segments: recording.segments)
                return
            }
        }
        if micURL != nil || sysURL != nil {
            player.play(
                micURL: micURL,
                systemURL: sysURL,
                preferredTrack: sysURL != nil ? .system : .microphone,
                from: clamped,
                segments: recording.segments)
        }
    }

    private var durationText: String {
        let total = Int(recording.duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : L10n.tr("%d분 %02d초", minutes, secs)
    }

    // MARK: - Export

    private func copyForSlack() {
        let text = ShareFormatters.slackMarkdown(for: recording)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showShareFeedback(L10n.tr("share.slack.copied"))
    }

    private func copyHighlights() {
        let text = ShareFormatters.highlightsMarkdown(for: recording)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showShareFeedback(L10n.tr("highlight.copied"))
    }

    private func exportSegmentAudioClip(_ segment: TranscriptSegment) {
        let speaker = recording.displayName(forSpeakerID: segment.speakerID)
        let ts = timecode(segment.range.start).replacingOccurrences(of: ":", with: "-")
        let rawName = "\(recording.title)_\(speaker)_\(ts).m4a"
        let safeName = rawName.replacingOccurrences(of: "/", with: "-")

        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName
        panel.allowedContentTypes = [.mpeg4Audio, .wav]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            if await model.exportAudioClip(for: segment, in: recording, to: url) {
                showShareFeedback(L10n.tr("clip.exportedToast"))
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func openFollowUpEmail() {
        let (subject, body) = ShareFormatters.followUpEmail(for: recording)
        if let service = NSSharingService(named: .composeEmail) {
            service.subject = subject
            service.perform(withItems: [body])
            return
        }
        if let url = ShareFormatters.mailtoURL(subject: subject, body: body) {
            NSWorkspace.shared.open(url)
        }
    }

    private func showShareFeedback(_ message: String) {
        windowState.showToast(message)
    }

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
            panel.prompt = L10n.tr("볼트 선택")
            panel.message = L10n.tr("전사문을 노트로 저장할 Obsidian 볼트 폴더를 고르세요.")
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
                windowState.showToast(L10n.tr("웹훅으로 보냈습니다."))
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
            Text(L10n.tr("웹훅 주소"))
                .font(.headline)
            TextField("https://hooks.zapier.com/…", text: $url)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 420)
                .onSubmit(save)
            Text(L10n.tr("전사문이 JSON으로 POST됩니다. Zapier·Make·n8n 모두 같은 방식입니다."))
                .font(.caption)
                .foregroundStyle(.secondary)

            if WebhookSender.isInsecure(url) {
                // Worth saying out loud: the transcript is the contents of a private meeting.
                Label(
                    L10n.tr("https가 아닙니다. 전사문이 암호화되지 않은 채 전송됩니다."),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(L10n.tr("취소")) { dismiss() }
                Button(L10n.tr("저장하고 보내기"), action: save)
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
    /// Calendar attendee names not yet assigned to another speaker, offered as 1-click renames.
    var suggestedNames: [String] = []
    /// True when this speaker has a diarized embedding eligible for voiceprint enrollment.
    var canEnrollVoiceprint: Bool = false
    /// True when a voiceprint already exists under this speaker's display name.
    var isVoiceprintEnrolled: Bool = false
    /// True when the transcript is currently filtered to this speaker's lines only.
    var isFiltered: Bool = false
    var onToggleFilter: (() -> Void)? = nil
    let onCommit: (String) -> Void
    let onMerge: (Speaker) -> Void
    var onEnrollVoiceprint: ((String) -> Void)? = nil

    @State private var draft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(SpeakerPalette.color(for: speaker.colorIndex))
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            TextField(L10n.tr("이름"), text: $draft)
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
            if !mergeTargets.isEmpty || !suggestedNames.isEmpty || canEnrollVoiceprint
                || onToggleFilter != nil
            {
                Menu {
                    if let onToggleFilter {
                        Button {
                            onToggleFilter()
                        } label: {
                            Label(
                                isFiltered
                                    ? L10n.tr("speaker.filter.clear")
                                    : L10n.tr("speaker.filter.onlyThis"),
                                systemImage: isFiltered
                                    ? "line.3.horizontal.decrease.circle.fill"
                                    : "line.3.horizontal.decrease.circle"
                            )
                        }
                        if canEnrollVoiceprint || !suggestedNames.isEmpty || !mergeTargets.isEmpty {
                            Divider()
                        }
                    }
                    if canEnrollVoiceprint, let onEnrollVoiceprint {
                        Button {
                            let target = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            onEnrollVoiceprint(target.isEmpty ? speaker.displayName : target)
                        } label: {
                            Label(
                                isVoiceprintEnrolled
                                    ? L10n.tr("음성 프로필 업데이트")
                                    : L10n.tr("음성 프로필로 기억하기"),
                                systemImage: isVoiceprintEnrolled
                                    ? "waveform.badge.checkmark"
                                    : "waveform.badge.plus"
                            )
                        }
                        if !suggestedNames.isEmpty || !mergeTargets.isEmpty {
                            Divider()
                        }
                    }
                    if !suggestedNames.isEmpty {
                        Section(L10n.tr("캘린더 참석자로 이름 변경")) {
                            ForEach(suggestedNames, id: \.self) { name in
                                Button(name) {
                                    draft = name
                                    onCommit(name)
                                }
                            }
                        }
                    }
                    if !mergeTargets.isEmpty {
                        // Every other speaker is a candidate, so the question stays "who is
                        // this really?" rather than a separate merge mode to enter and leave.
                        ForEach(mergeTargets) { other in
                            Button(L10n.tr("‘%@’(으)로 합치기", other.displayName)) {
                                onMerge(other)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel(L10n.tr("%@ 작업", speaker.displayName))
                .help(L10n.tr("참석자 음성 프로필·이름 추천·합치기"))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            isFiltered ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(isFocused ? 0.25 : 0.12),
            in: .capsule
        )
        .overlay(
            Capsule()
                .strokeBorder(isFiltered ? Color.accentColor : Color.clear, lineWidth: 1)
        )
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
    let isActiveSearchHit: Bool
    let searchQuery: String
    let translatedText: String?
    let showsOriginalWithTranslation: Bool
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
    let onHighlight: (HighlightColor?) -> Void
    let onExportClip: () -> Void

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
                    Menu {
                        ForEach(speakers) { candidate in
                            Button {
                                onAssignSpeaker(candidate.id)
                            } label: {
                                if candidate.id == segment.speakerID {
                                    Label(candidate.displayName, systemImage: "checkmark")
                                } else {
                                    Text(candidate.displayName)
                                }
                            }
                        }
                        Divider()
                        Button(L10n.tr("새 참석자로 지정…")) {
                            newSpeakerDraft = ""
                            isNamingSpeaker = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(SpeakerPalette.color(for: speaker?.colorIndex ?? 0))
                                .frame(width: 9, height: 9)
                            Text(speaker?.displayName ?? fallbackName)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                            if isHovered {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.tr("segment.speaker.clickHelp"))
                }
                Button(timecode) { onPlay() }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help(L10n.tr("이 지점부터 재생"))

                if let highlight = segment.highlight {
                    Text(highlight.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(highlight.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(highlight.swiftUIColor.opacity(0.16), in: .capsule)
                }

                Spacer(minLength: 0)

                // Subtle hover quick actions surface editing, playback, and split/merge controls
                // without cluttering the page at rest or shifting row height.
                HStack(spacing: 8) {
                    Menu {
                        highlightMenuItems
                    } label: {
                        Image(systemName: "highlighter")
                            .font(.system(size: 11))
                            .foregroundStyle(
                                segment.highlight?.swiftUIColor ?? Color.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.tr("highlight.menu"))

                    Button {
                        onPlay()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.tr("이 지점부터 재생"))

                    Button {
                        beginEditing()
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.tr("텍스트 수정"))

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
                    .help(L10n.tr("발언 작업"))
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
                    Button(L10n.tr("저장"), action: commit)
                        .keyboardShortcut(.return, modifiers: .command)
                    Button(L10n.tr("취소")) { endEditing() }
                        .keyboardShortcut(.escape, modifiers: [])
                }
                .controlSize(.small)
                .font(.caption)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    if let translatedText, !showsOriginalWithTranslation {
                        Text(Self.highlightedText(
                            translatedText, query: searchQuery, isActiveMatch: isActiveSearchHit))
                            .font(bodyFont)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(Self.highlightedText(
                            segment.text, query: searchQuery, isActiveMatch: isActiveSearchHit))
                            .font(bodyFont)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if let translatedText {
                            Text(Self.highlightedText(
                                translatedText, query: searchQuery, isActiveMatch: isActiveSearchHit))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 8)
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.accentColor.opacity(0.45))
                                        .frame(width: 2)
                                }
                        }
                    }
                }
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
            rowBackgroundColor,
            in: .rect(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isActiveSearchHit ? Color.orange.opacity(0.75) : Color.clear,
                    lineWidth: 1.5
                )
        )
        .onHover { isHovered = $0 }
        .overlay(alignment: .leading) {
            if isPlaying {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3)
            } else if let highlight = segment.highlight {
                Capsule()
                    .fill(highlight.swiftUIColor)
                    .frame(width: 3)
            }
        }
        // The participant diarization never separated out has no entry to pick from, so one is
        // named here and the line handed to them in the same step.
        .alert(L10n.tr("새 참석자로 지정"), isPresented: $isNamingSpeaker) {
            TextField(L10n.tr("이름"), text: $newSpeakerDraft)
            Button(L10n.tr("지정")) {
                let name = newSpeakerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                onAssignNewSpeaker(name)
            }
            Button(L10n.tr("취소"), role: .cancel) {}
        } message: {
            Text(L10n.tr("이 발언을 새 참석자에게 배정합니다."))
        }
        .alert(L10n.tr("단어 위치에서 문장 분할"), isPresented: $isSplittingByWord) {
            TextField(L10n.tr("분할 기준 단어"), text: $splitWordDraft)
            Button(L10n.tr("분할")) {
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
            Button(L10n.tr("취소"), role: .cancel) {}
        } message: {
            Text(L10n.tr("segment.splitByWord.hint"))
        }
    }

    private var rowBackgroundColor: Color {
        if isPlaying { return Color.accentColor.opacity(0.14) }
        if let highlight = segment.highlight { return highlight.swiftUIColor.opacity(0.13) }
        if isHovered { return Color.primary.opacity(0.035) }
        return .clear
    }

    @ViewBuilder
    private var highlightMenuItems: some View {
        ForEach(HighlightColor.allCases) { color in
            Button {
                onHighlight(segment.highlight == color ? nil : color)
            } label: {
                if segment.highlight == color {
                    Label(color.displayName, systemImage: "checkmark")
                } else {
                    Text(color.displayName)
                }
            }
        }
        if segment.highlight != nil {
            Divider()
            Button(L10n.tr("highlight.clear"), role: .destructive) {
                onHighlight(nil)
            }
        }
    }

    @ViewBuilder
    private var segmentActionMenuItems: some View {
        Menu {
            highlightMenuItems
        } label: {
            Label(L10n.tr("highlight.menu"), systemImage: "highlighter")
        }
        Button {
            onExportClip()
        } label: {
            Label(L10n.tr("clip.exportMenu"), systemImage: "waveform.badge.plus")
        }
        Divider()
        Button(L10n.tr("텍스트 수정")) { beginEditing() }
        if speakers.count > 1 {
            Menu(L10n.tr("참석자 지정")) {
                ForEach(speakers.filter { $0.id != segment.speakerID }) { other in
                    Button(other.displayName) { onAssignSpeaker(other.id) }
                }
            }
        }
        Button(L10n.tr("새 참석자로 지정…")) {
            newSpeakerDraft = ""
            isNamingSpeaker = true
        }
        Divider()
        if let onSplitAtCurrentTime {
            Button(L10n.tr("현재 재생 위치에서 문장 분할")) {
                onSplitAtCurrentTime()
            }
        }
        if onSplitAtTextOffset != nil {
            Button(L10n.tr("특정 단어 위치에서 문장 분할…")) {
                splitWordDraft = ""
                isSplittingByWord = true
            }
        }
        if let onMergeWithPrevious {
            Button(L10n.tr("이전 문장과 합치기")) {
                onMergeWithPrevious()
            }
        }
        if let onMergeWithNext {
            Button(L10n.tr("다음 문장과 합치기")) {
                onMergeWithNext()
            }
        }
    }

    /// Highlights every case-insensitive occurrence of `query` inside `text`, distinguishing the
    /// currently focused Find match (`⌘G` / `⇧⌘G`) in warm orange from background hits in yellow.
    private static func highlightedText(
        _ text: String, query: String, isActiveMatch: Bool
    ) -> AttributedString {
        var attributed = AttributedString(text)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return attributed }

        let tint = isActiveMatch ? Color.orange.opacity(0.45) : Color.yellow.opacity(0.38)
        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
            let range = attributed[searchStart..<attributed.endIndex].range(
                of: needle, options: [.caseInsensitive, .diacriticInsensitive])
        {
            attributed[range].backgroundColor = tint
            attributed[range].foregroundColor = .primary
            searchStart = range.upperBound
        }
        return attributed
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

enum PlaybackMixMode: CaseIterable {
    case both
    case microphoneOnly
    case systemOnly

    var shortLabel: String {
        switch self {
        case .both: return L10n.tr("playback.mixMode.both")
        case .microphoneOnly: return L10n.tr("내 마이크")
        case .systemOnly: return L10n.tr("상대 오디오")
        }
    }

    var systemImage: String {
        switch self {
        case .both: return "waveform.badge.mic"
        case .microphoneOnly: return "mic.fill"
        case .systemOnly: return "speaker.wave.2.fill"
        }
    }
}

/// Synchronized dual-track audio player that mixes microphone + system audio together by default
/// while letting the listener solo either track on the fly.
@MainActor
@Observable
final class TrackPlayer {
    private(set) var isPlaying = false
    /// Seconds from the start of the loaded recording. Kept current while playing, and after a seek.
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Primary track loaded (non-nil whenever at least one track is loaded).
    private(set) var track: AudioTrack?
    /// True when both microphone and system audio tracks are available simultaneously.
    private(set) var hasDualTracks = false
    /// Active mix mode when both tracks exist (`both` / `microphoneOnly` / `systemOnly`).
    private(set) var mixMode: PlaybackMixMode = .both
    /// Optional A-B loop start and end markers for repeated review.
    private(set) var loopStart: TimeInterval?
    private(set) var loopEnd: TimeInterval?
    /// Playback speed multiplier (`1.0`, `1.25`, `1.5`, `2.0`).
    private(set) var rate: Float = 1.0
    /// Normalized RMS waveform bars (`0…1`) for the currently loaded recording.
    private(set) var waveform: [Float] = []
    /// When enabled, skips silent gaps >= 1.5s between transcript segments during playback.
    var skipsSilence: Bool = UserDefaults.standard.bool(forKey: "VoiceLog.skipSilence") {
        didSet {
            guard skipsSilence != oldValue else { return }
            UserDefaults.standard.set(skipsSilence, forKey: "VoiceLog.skipSilence")
        }
    }

    var isLoaded: Bool { micPlayer != nil || systemPlayer != nil }

    /// Track filter passed to `PlaybackCursor` (`nil` means follow segments across BOTH tracks).
    var activeCursorTrack: AudioTrack? {
        if hasDualTracks {
            switch mixMode {
            case .both: return nil
            case .microphoneOnly: return .microphone
            case .systemOnly: return .system
            }
        }
        return track
    }

    private static let supportedRates: [Float] = [1.0, 1.25, 1.5, 2.0]

    var rateLabel: String {
        rate == floor(rate) ? "\(Int(rate))x" : String(format: "%gx", rate)
    }

    private var micPlayer: AVAudioPlayer?
    private var systemPlayer: AVAudioPlayer?
    private var currentMicURL: URL?
    private var currentSystemURL: URL?
    private var allSegments: [TranscriptSegment] = []
    private var speechIntervals: [TimeRange] = []
    private var ticker: Timer?
    private var waveformTask: Task<Void, Never>?

    private static let tickInterval: TimeInterval = 0.1

    private var masterPlayer: AVAudioPlayer? {
        switch (micPlayer, systemPlayer) {
        case (let m?, let s?):
            return m.duration >= s.duration ? m : s
        case (let m?, nil):
            return m
        case (nil, let s?):
            return s
        case (nil, nil):
            return nil
        }
    }

    func cycleRate() {
        let idx = Self.supportedRates.firstIndex(of: rate) ?? 0
        let next = Self.supportedRates[(idx + 1) % Self.supportedRates.count]
        rate = next
        micPlayer?.rate = next
        systemPlayer?.rate = next
    }

    func cycleMixMode() {
        guard hasDualTracks else { return }
        let all = PlaybackMixMode.allCases
        let idx = all.firstIndex(of: mixMode) ?? 0
        mixMode = all[(idx + 1) % all.count]
        applyVolumes()
        refreshSpeechIntervals()
    }

    /// 3-step A-B loop control: set A -> set B (and loop) -> clear.
    func toggleABLoop() {
        guard isLoaded else { return }
        if loopStart == nil {
            loopStart = currentTime
            loopEnd = nil
        } else if loopEnd == nil, let start = loopStart {
            if currentTime > start + 0.3 {
                loopEnd = currentTime
                startSynchronized(at: start)
            } else {
                // If user tapped B before A or too close, reset cleanly.
                loopStart = nil
                loopEnd = nil
            }
        } else {
            clearABLoop()
        }
    }

    func clearABLoop() {
        loopStart = nil
        loopEnd = nil
    }

    func play(
        micURL: URL?,
        systemURL: URL?,
        preferredTrack: AudioTrack,
        from offset: TimeInterval,
        segments: [TranscriptSegment] = []
    ) {
        load(micURL: micURL, systemURL: systemURL, preferredTrack: preferredTrack)
        allSegments = segments
        refreshSpeechIntervals()
        guard isLoaded else { return }
        startSynchronized(at: clamp(offset))
    }

    /// Resumes where playback left off.
    func resume() {
        guard isLoaded else { return }
        startSynchronized(at: clamp(currentTime))
    }

    func pause() {
        micPlayer?.pause()
        systemPlayer?.pause()
        isPlaying = false
        stopTicking()
    }

    func toggle() {
        isPlaying ? pause() : resume()
    }

    /// Moves the playhead without changing whether audio is running.
    func seek(to time: TimeInterval) {
        guard isLoaded else { return }
        let clamped = clamp(time)
        if isPlaying {
            startSynchronized(at: clamped)
        } else {
            positionPlayers(at: clamped)
            currentTime = clamped
        }
    }

    /// Jumps backward or forward by `delta` seconds (e.g. `-5` / `+5`).
    func seekRelative(_ delta: TimeInterval) {
        seek(to: currentTime + delta)
    }

    func stop() {
        waveformTask?.cancel()
        waveformTask = nil
        micPlayer?.stop()
        systemPlayer?.stop()
        micPlayer = nil
        systemPlayer = nil
        currentMicURL = nil
        currentSystemURL = nil
        track = nil
        hasDualTracks = false
        mixMode = .both
        loopStart = nil
        loopEnd = nil
        allSegments = []
        speechIntervals = []
        waveform = []
        isPlaying = false
        currentTime = 0
        duration = 0
        stopTicking()
    }

    // MARK: - Private

    private func load(micURL: URL?, systemURL: URL?, preferredTrack: AudioTrack) {
        if currentMicURL == micURL && currentSystemURL == systemURL && isLoaded {
            return
        }
        waveformTask?.cancel()
        micPlayer?.stop()
        systemPlayer?.stop()

        micPlayer = micURL.flatMap { try? AVAudioPlayer(contentsOf: $0) }
        systemPlayer = systemURL.flatMap { try? AVAudioPlayer(contentsOf: $0) }
        micPlayer?.enableRate = true
        systemPlayer?.enableRate = true
        micPlayer?.rate = rate
        systemPlayer?.rate = rate
        micPlayer?.prepareToPlay()
        systemPlayer?.prepareToPlay()

        currentMicURL = micURL
        currentSystemURL = systemURL
        hasDualTracks = (micPlayer != nil && systemPlayer != nil)
        mixMode = .both
        track =
            (preferredTrack == .microphone && micPlayer != nil)
            ? .microphone
            : (systemPlayer != nil ? .system : .microphone)
        applyVolumes()

        duration = max(micPlayer?.duration ?? 0, systemPlayer?.duration ?? 0)
        currentTime = 0
        waveform = []

        let capturedMic = micURL
        let capturedSys = systemURL
        waveformTask = Task { [weak self] in
            let micBins =
                capturedMic != nil
                ? await AudioWaveform.samples(from: capturedMic!, binCount: 96) : []
            let sysBins =
                capturedSys != nil
                ? await AudioWaveform.samples(from: capturedSys!, binCount: 96) : []
            guard !Task.isCancelled else { return }
            let combined: [Float]
            if !micBins.isEmpty && !sysBins.isEmpty && micBins.count == sysBins.count {
                combined = zip(micBins, sysBins).map { max($0, $1) }
            } else {
                combined = !sysBins.isEmpty ? sysBins : micBins
            }
            await MainActor.run {
                guard let self, self.currentMicURL == capturedMic,
                    self.currentSystemURL == capturedSys
                else { return }
                self.waveform = combined
            }
        }
    }

    private func applyVolumes() {
        if hasDualTracks {
            switch mixMode {
            case .both:
                micPlayer?.volume = 1.0
                systemPlayer?.volume = 1.0
            case .microphoneOnly:
                micPlayer?.volume = 1.0
                systemPlayer?.volume = 0.0
            case .systemOnly:
                micPlayer?.volume = 0.0
                systemPlayer?.volume = 1.0
            }
        } else {
            micPlayer?.volume = 1.0
            systemPlayer?.volume = 1.0
        }
    }

    private func refreshSpeechIntervals() {
        speechIntervals = SilenceSkipper.speechIntervals(
            from: allSegments, track: activeCursorTrack)
    }

    private func positionPlayers(at time: TimeInterval) {
        if let micPlayer {
            micPlayer.currentTime = min(time, max(0, micPlayer.duration - 0.05))
        }
        if let systemPlayer {
            systemPlayer.currentTime = min(time, max(0, systemPlayer.duration - 0.05))
        }
    }

    private func startSynchronized(at time: TimeInterval) {
        micPlayer?.stop()
        systemPlayer?.stop()
        micPlayer?.rate = rate
        systemPlayer?.rate = rate
        applyVolumes()
        positionPlayers(at: time)
        currentTime = time

        if let micPlayer, let systemPlayer {
            micPlayer.prepareToPlay()
            systemPlayer.prepareToPlay()
            let startAt = max(micPlayer.deviceCurrentTime, systemPlayer.deviceCurrentTime) + 0.04
            if time < micPlayer.duration - 0.05 {
                micPlayer.play(atTime: startAt)
            }
            if time < systemPlayer.duration - 0.05 {
                systemPlayer.play(atTime: startAt)
            }
        } else {
            masterPlayer?.play()
        }

        isPlaying = true
        startTicking()
    }

    private func clamp(_ time: TimeInterval) -> TimeInterval {
        min(max(0, time), max(0, duration - 0.05))
    }

    private func startTicking() {
        stopTicking()
        ticker = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let master = self.masterPlayer else { return }
                let anyRunning =
                    (self.micPlayer?.isPlaying ?? false) || (self.systemPlayer?.isPlaying ?? false)
                var now = master.currentTime
                if let start = self.loopStart, let end = self.loopEnd, end > start + 0.2,
                    anyRunning, now >= end
                {
                    let clamped = self.clamp(start)
                    self.startSynchronized(at: clamped)
                    self.currentTime = clamped
                    return
                }
                if self.skipsSilence, anyRunning,
                    let target = SilenceSkipper.skipTarget(at: now, intervals: self.speechIntervals)
                {
                    let clamped = self.clamp(target)
                    self.startSynchronized(at: clamped)
                    now = clamped
                }
                self.currentTime = now
                if !anyRunning {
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

// MARK: - Waveform Seek Bar

/// Click-and-drag audio waveform scrub bar showing speech energy across the loaded track so
/// the user can spot spoken passages and silent gaps at a glance.
private struct WaveformSeekBar: View {
    let samples: [Float]
    let progress: Double
    var bookmarkFractions: [Double] = []
    var loopStartFraction: Double? = nil
    var loopEndFraction: Double? = nil
    let onSeek: (Double) -> Void

    @State private var dragFraction: Double?

    private var displayedProgress: Double {
        min(max(dragFraction ?? progress, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height = geo.size.height
            let bars = samples.isEmpty ? Self.placeholderBars : samples
            let count = bars.count
            let gap: CGFloat = 1.5
            let barWidth = max(1.5, (width - gap * CGFloat(max(0, count - 1))) / CGFloat(max(1, count)))
            let playheadX = width * displayedProgress

            Canvas { ctx, size in
                if let a = loopStartFraction {
                    let startX = width * CGFloat(a)
                    let endX = width * CGFloat(loopEndFraction ?? a)
                    let bandWidth = max(2, endX - startX)
                    let bandRect = CGRect(x: startX, y: 0, width: bandWidth, height: size.height)
                    ctx.fill(
                        Path(roundedRect: bandRect, cornerRadius: 3),
                        with: .color(Color.purple.opacity(0.22)))
                }

                let midY = size.height / 2
                for (index, rawAmplitude) in bars.enumerated() {
                    let x = CGFloat(index) * (barWidth + gap)
                    let fraction = (CGFloat(index) + 0.5) / CGFloat(count)
                    let barHeight = max(2.5, CGFloat(rawAmplitude) * (size.height - 4))
                    let rect = CGRect(
                        x: x,
                        y: midY - barHeight / 2,
                        width: barWidth,
                        height: barHeight)
                    let path = Path(roundedRect: rect, cornerRadius: barWidth / 2)
                    let isPlayed = fraction <= displayedProgress
                    ctx.fill(
                        path,
                        with: .color(
                            isPlayed
                                ? Color.accentColor
                                : Color.secondary.opacity(samples.isEmpty ? 0.18 : 0.34)))
                }

                // Bookmark pin markers along the waveform
                for fraction in bookmarkFractions {
                    let bx = min(max(1, width * CGFloat(fraction)), size.width - 2)
                    let pinRect = CGRect(x: bx - 1, y: 0, width: 2, height: size.height)
                    ctx.fill(
                        Path(roundedRect: pinRect, cornerRadius: 1),
                        with: .color(Color.orange.opacity(0.9)))
                }

                // Crisp playhead marker
                let cursorRect = CGRect(
                    x: min(max(0, playheadX - 1), size.width - 2),
                    y: 1,
                    width: 2,
                    height: size.height - 2)
                ctx.fill(
                    Path(roundedRect: cursorRect, cornerRadius: 1),
                    with: .color(Color.primary.opacity(0.85)))
            }
            .frame(height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = min(max(Double(value.location.x / width), 0), 1)
                        dragFraction = frac
                        onSeek(frac)
                    }
                    .onEnded { value in
                        let frac = min(max(Double(value.location.x / width), 0), 1)
                        onSeek(frac)
                        dragFraction = nil
                    })
        }
        .frame(height: 24)
        .accessibilityElement()
        .accessibilityLabel(L10n.tr("재생 위치"))
        .accessibilityValue("\(Int(displayedProgress * 100))%")
    }

    private static let placeholderBars: [Float] = Array(repeating: 0.14, count: 64)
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

extension HighlightColor {
    var swiftUIColor: Color {
        switch self {
        case .yellow: return .orange
        case .green: return .green
        case .blue: return .blue
        case .pink: return .pink
        }
    }
}

// MARK: - Responder-Aware Playback Key Monitor

/// Manages a local `.keyDown` `NSEvent` monitor for modifier-free playback keys (Space / ← / →)
/// while automatically yielding whenever any text control across the window has focus.
@MainActor
private final class PlaybackKeyMonitor {
    private nonisolated(unsafe) var monitorToken: Any?

    func start(handler: @escaping @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool) {
        stop()
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags
            let consumed = MainActor.assumeIsolated {
                handler(keyCode, modifiers)
            }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
    }

    static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder is NSText || responder is NSTextField || responder is NSComboBox {
            return true
        }
        return false
    }

    deinit {
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
        }
    }
}
