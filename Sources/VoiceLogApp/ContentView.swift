import CoreSpotlight
import SwiftUI
import VoiceLogCore

struct ContentView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    @Bindable var dictation: DictationController
    @Bindable var updater: UpdateController
    @Bindable var meetingMonitor: MeetingMonitor
    @Bindable var calendar: CalendarService
    @Bindable var reminders: RemindersService

    @State private var isDropTargeted = false
    /// Sidebar and sheet state. Owned per-window here and read by the menu bar through
    /// `focusedSceneValue`, so each window keeps its own.
    @State private var windowState = WindowState()
    @State private var didAutoSelectInitialRecording = false
    @State private var isLiveMemoExpanded = true

    var body: some View {
        NavigationSplitView(columnVisibility: $windowState.columnVisibility) {
            SidebarView(
                model: model, dictation: dictation, meetingMonitor: meetingMonitor,
                calendar: calendar, windowState: windowState)
                .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 350)
                // SwiftUI's own sidebar button crashed the app every time the sidebar was
                // reopened. Pressing it re-vends the toolbar from inside the window's layout
                // pass, and the constraint invalidation that follows is one AppKit refuses
                // mid-layout. Assigning `columnVisibility` reaches the same end without going
                // through the toolbar, so the built-in control is replaced by one that does that.
                .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                if model.phase.isRecordingOrPaused {
                    LiveRecordingMemoBar(
                        model: model, intelligence: intelligence, isExpanded: $isLiveMemoExpanded)
                    Divider()
                }
                if let recording = model.selectedRecording {
                    TranscriptView(
                        model: model, intelligence: intelligence, recording: recording,
                        windowState: windowState
                    )
                    .navigationTitle(recording.title)
                } else {
                    EmptyDetailView(model: model, windowState: windowState)
                        .navigationTitle("VoiceLog")
                }
            }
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
        .overlay(alignment: .bottom) {
            if let notice = windowState.toast {
                HStack(spacing: 8) {
                    Image(systemName: notice.systemImage)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(notice.tint)
                    Text(notice.message)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.regularMaterial, in: .capsule)
                .overlay(
                    Capsule()
                        .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .padding(.bottom, 22)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isStaticText)
            }
        }
        .alert(
            L10n.tr("오류"),
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button(L10n.tr("확인"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $windowState.isShowingURLPrompt) {
            urlPrompt
        }
        .sheet(isPresented: $updater.isPresentingSheet) {
            UpdateCheckSheet(updater: updater)
        }
        .sheet(isPresented: $windowState.isShowingCrossMeetingAsk) {
            CrossMeetingAskSheet(model: model, intelligence: intelligence) { id in
                model.selectedRecordingID = id
            }
        }
        .sheet(isPresented: $windowState.isShowingVoiceMemos) {
            VoiceMemosSheet(model: model)
        }
        .sheet(isPresented: $windowState.isShowingActionItems) {
            ActionItemsSheet(
                model: model,
                intelligence: intelligence,
                reminders: reminders
            ) { id in
                model.selectedRecordingID = id
            }
        }
        .sheet(isPresented: $windowState.isShowingWeeklyDashboard) {
            WeeklyDashboardSheet(
                model: model,
                intelligence: intelligence
            ) { id in
                model.selectedRecordingID = id
            }
        }
        // Confirmed rather than done outright: the existing transcript is replaced, and any
        // corrections typed into it or speaker names given to it go with it. Presented here
        // rather than in `TranscriptView` so the Record menu and the toolbar share one
        // confirm and neither path can skip it.
        .confirmationDialog(
            L10n.tr("전사문을 다시 만들까요?"),
            isPresented: $windowState.isConfirmingReprocess,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("다시 처리"), role: .destructive) {
                guard let recording = model.selectedRecording else { return }
                Task { await model.reprocess(recording) }
            }
            Button(L10n.tr("취소"), role: .cancel) {}
        } message: {
            Text(reprocessMessage)
        }
        .confirmationDialog(
            L10n.tr(
                "recording.delete.confirmTitle",
                windowState.pendingDeleteRecording?.title ?? ""),
            isPresented: Binding(
                get: { windowState.pendingDeleteRecording != nil },
                set: { if !$0 { windowState.pendingDeleteRecording = nil } }),
            titleVisibility: .visible
        ) {
            Button(L10n.tr("삭제"), role: .destructive) {
                guard let target = windowState.pendingDeleteRecording else { return }
                windowState.pendingDeleteRecording = nil
                Task { await model.delete(target) }
            }
            Button(L10n.tr("취소"), role: .cancel) {
                windowState.pendingDeleteRecording = nil
            }
        } message: {
            Text(L10n.tr("recording.delete.confirmMessage"))
        }
        .onChange(of: windowState.columnVisibility) { _, _ in
            windowState.sidebarVisibilityChanged()
        }
        .onChange(of: model.recordings.count) { _, _ in
            autoSelectIfNeeded()
        }
        .onAppear {
            autoSelectIfNeeded()
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            if let id = SpotlightIndexer.recordingID(from: activity) {
                model.selectedRecordingID = id
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .voiceLogShortcutStartRecording)) { _ in
            Task { await model.startRecording() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .voiceLogShortcutStopRecording)) { _ in
            Task { await model.stopRecording() }
        }
        .focusedSceneValue(\.windowState, windowState)
        .toolbar { sidebarToggle }
    }

    /// Selects the newest recording once on initial load so the user lands directly on their
    /// latest meeting instead of an empty detail pane.
    private func autoSelectIfNeeded() {
        guard !didAutoSelectInitialRecording, model.selectedRecordingID == nil else { return }
        guard let newest = model.recordings.max(by: { $0.createdAt < $1.createdAt }) else { return }
        didAutoSelectInitialRecording = true
        model.selectedRecordingID = newest.id
    }

    /// The link-import sheet. Lives here rather than in the sidebar so it can open even
    /// while the sidebar is hidden — the menu sets the same flag.
    private var urlPrompt: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("영상 링크에서 가져오기"))
                .font(.headline)
            TextField("https://…", text: $windowState.urlDraft)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 380)
                .onSubmit(startURLImport)
            Text(L10n.tr("YouTube를 비롯해 yt-dlp이 지원하는 사이트의 오디오를 받아 전사합니다."))
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.tr("취소")) { windowState.isShowingURLPrompt = false }
                Button(L10n.tr("가져오기"), action: startURLImport)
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
        let speakersLabel =
            model.expectedSpeakers > 0
            ? L10n.tr("참석자 %d명", model.expectedSpeakers)
            : L10n.tr("참석자 자동")
        var text = L10n.tr(
            "reprocess.confirm.message", model.transcriptionEngine.displayName, speakersLabel)
        if model.transcriptionEngine == .whisperLargeV3 {
            text += "\n\n" + L10n.tr("reprocess.confirm.whisperNote")
        }
        return text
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
                Label(L10n.tr("사이드바"), systemImage: "sidebar.leading")
            }
            .help(windowState.isSidebarVisible ? L10n.tr("사이드바 숨기기") : L10n.tr("사이드바 보기"))
            // The ⌃⌘S shortcut lives on the View menu item in `AppCommands`, which is what
            // advertises it. Declaring it here too would register the same key twice.
        }
    }
}

// MARK: - Live Recording Scratchpad (Granola-Style)

/// Collapsible scratchpad docked above the detail view during a live recording so the user
/// can jot rough keywords or thoughts that AI will expand using the finished transcript.
private struct LiveRecordingMemoBar: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    @Binding var isExpanded: Bool

    @State private var isAskingCustom = false
    @State private var customQuestion = ""

    private var hasCopilotOutput: Bool {
        intelligence.isRunningLiveCopilot
            || !intelligence.liveCopilotAnswer.isEmpty
            || intelligence.liveCopilotError != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.phase == .paused ? Color.orange : Color.red)
                    .frame(width: 8, height: 8)
                Text(headerTitle)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(timecode(model.elapsed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !isExpanded, !model.liveMemoDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(
                        model.liveMemoDraft
                            .replacingOccurrences(of: "\n", with: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 220, alignment: .trailing)
                }

                copilotMenu

                Button {
                    model.addLiveBookmark()
                } label: {
                    Label(
                        model.liveBookmarks.isEmpty
                            ? L10n.tr("북마크 (⌘M)")
                            : L10n.tr("북마크 (%d)", model.liveBookmarks.count),
                        systemImage: "bookmark.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14), in: .capsule)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("현재 위치 북마크 추가 (⌘M)"))

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Label(
                        isExpanded ? L10n.tr("메모 접기") : L10n.tr("메모 펼치기"),
                        systemImage: isExpanded ? "chevron.up" : "chevron.down"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            if isAskingCustom {
                copilotQuestionBar
            }

            if hasCopilotOutput {
                copilotResultBox
            }

            if let countdown = model.autoStopCountdown {
                autoStopCountdownBanner(secondsRemaining: max(1, Int(ceil(countdown))))
            }

            if let warning = model.healthWarning {
                audioHealthWarningBanner(warning)
            }

            if let endedTitle = model.calendarEndReminderTitle {
                calendarEndReminderBanner(meetingTitle: endedTitle)
            }

            if let prev = model.previousMeetingContext {
                previousMeetingContextBanner(prev)
            }

            if !model.liveBookmarks.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.liveBookmarks) { bm in
                            HStack(spacing: 4) {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.orange)
                                Text(timecode(bm.time))
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                Button {
                                    model.removeLiveBookmark(id: bm.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.12), in: .capsule)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 6)
            }

            if isExpanded {
                ZStack(alignment: .topLeading) {
                    if model.liveMemoDraft.isEmpty {
                        Text(L10n.tr("memo.live.placeholder"))
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 7)
                            .padding(.leading, 9)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $model.liveMemoDraft)
                        .font(.callout)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                }
                .frame(height: 116)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
        }
        .background(Color.accentColor.opacity(0.05))
    }

    private var copilotMenu: some View {
        Menu {
            Button {
                triggerCopilot(.recentCatchup)
            } label: {
                Label(L10n.tr("copilot.mode.recentCatchup"), systemImage: "clock.arrow.circlepath")
            }
            Button {
                triggerCopilot(.meetingSoFar)
            } label: {
                Label(L10n.tr("copilot.mode.meetingSoFar"), systemImage: "list.bullet.rectangle")
            }
            Divider()
            Button {
                isAskingCustom.toggle()
            } label: {
                Label(L10n.tr("copilot.mode.askCustom"), systemImage: "questionmark.bubble")
            }
        } label: {
            HStack(spacing: 4) {
                if intelligence.isRunningLiveCopilot {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "sparkles")
                        .font(.caption2.weight(.semibold))
                }
                Text(L10n.tr("copilot.button"))
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.14), in: .capsule)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!intelligence.isReady || intelligence.isRunningLiveCopilot)
        .help(
            intelligence.isReady
                ? L10n.tr("copilot.help")
                : L10n.tr("copilot.help.notReady"))
    }

    private var copilotQuestionBar: some View {
        HStack(spacing: 6) {
            TextField(L10n.tr("copilot.custom.placeholder"), text: $customQuestion)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .onSubmit(submitCustomCopilot)
            Button(L10n.tr("질문"), action: submitCustomCopilot)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(
                    customQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || intelligence.isRunningLiveCopilot)
            Button {
                isAskingCustom = false
                customQuestion = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var copilotResultBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(
                    intelligence.liveCopilotTitle.isEmpty
                        ? L10n.tr("copilot.button")
                        : intelligence.liveCopilotTitle
                )
                .font(.caption.weight(.semibold))
                if intelligence.isRunningLiveCopilot {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                if intelligence.isRunningLiveCopilot {
                    Button(L10n.tr("중지")) {
                        intelligence.cancelLiveCopilot()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                } else {
                    Button {
                        intelligence.clearLiveCopilot()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            if let error = intelligence.liveCopilotError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if !intelligence.liveCopilotAnswer.isEmpty {
                ScrollView {
                    MarkdownNoteView(text: intelligence.liveCopilotAnswer)
                }
                .frame(maxHeight: 150)
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func triggerCopilot(_ mode: LiveCopilotMode) {
        let caption = model.fullLiveCaption.isEmpty ? model.liveCaption : model.fullLiveCaption
        let memo = model.liveMemoDraft
        Task {
            await intelligence.runLiveCopilot(mode: mode, captionText: caption, memo: memo)
        }
    }

    private func submitCustomCopilot() {
        let q = customQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        customQuestion = ""
        isAskingCustom = false
        triggerCopilot(.custom(q))
    }

    private func autoStopCountdownBanner(secondsRemaining: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "timer")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
            Text(L10n.tr("health.autoStop.countdownBanner", secondsRemaining))
                .font(.caption.weight(.medium).monospacedDigit())
            Spacer(minLength: 6)
            Button(L10n.tr("계속 녹음")) {
                model.snoozeAutoStop()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            Button(L10n.tr("지금 중지")) {
                Task { await model.stopRecording() }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func audioHealthWarningBanner(_ warning: RecordingHealthWarning) -> some View {
        HStack(spacing: 8) {
            Image(systemName: warning.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(warning.title)
                    .font(.caption.weight(.semibold))
                Text(warning.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button {
                model.dismissHealthWarning()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("닫기"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func calendarEndReminderBanner(meetingTitle: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar.badge.clock")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            Text(L10n.tr("health.calendarEnd.banner", meetingTitle))
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 6)
            Button(L10n.tr("녹음 중지")) {
                Task { await model.stopRecording() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
            Button(L10n.tr("계속 녹음")) {
                model.dismissCalendarEndReminder()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func previousMeetingContextBanner(_ match: RecurringMeetingMatch) -> some View {
        let prev = match.previousRecording
        let dateStr = prev.createdAt.formatted(date: .abbreviated, time: .omitted)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(
                    match.openActionItems.isEmpty
                        ? L10n.tr("recurring.banner.titleNoTasks", prev.title, dateStr)
                        : L10n.tr(
                            "recurring.banner.titleWithTasks", prev.title, dateStr,
                            match.openActionItems.count)
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                Spacer(minLength: 6)
                Button(L10n.tr("recurring.copyToMemo")) {
                    model.copyPreviousMeetingContextToLiveMemo()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button {
                    model.dismissPreviousMeetingContext()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if !match.openActionItems.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(match.openActionItems.prefix(4)) { item in
                        HStack(spacing: 6) {
                            Button {
                                Task { await model.togglePreviousMeetingActionItem(withID: item.id) }
                            } label: {
                                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                                    .font(.caption)
                                    .foregroundStyle(item.isCompleted ? Color.green : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            if let owner = item.owner, !owner.isEmpty {
                                Text("[\(owner)]")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(item.text)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
            } else if let excerpt = match.latestSummaryExcerpt {
                Text(excerpt)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private var headerTitle: String {
        if let meeting = model.activeCalendarMeeting {
            return L10n.tr("memo.live.headerWithTitle", meeting.title)
        }
        return L10n.tr("녹음 중 메모")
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

// MARK: - Sidebar (Apple Notes / Yogurt Style)

private struct SidebarView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var dictation: DictationController
    @Bindable var meetingMonitor: MeetingMonitor
    @Bindable var calendar: CalendarService
    @Bindable var windowState: WindowState

    @State private var renaming: Recording?
    @State private var isShowingQuickSettings = false
    @State private var isEditingVocabulary = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<Recording.ID> = []
    @State private var isAddingBatchTag = false
    @State private var batchTagDraft = ""
    @State private var isConfirmingBatchDelete = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var groupedSections: [RecordingSection] {
        RecordingSection.group(model.filteredRecordings)
    }

    var body: some View {
        VStack(spacing: 0) {
            actionHeader
            statusBanners
            searchField
            dashboardHubBar
            if model.hasPinnedRecordings || !model.allTags.isEmpty {
                filterChipsStrip
            }
            recordingsList
            Divider()
            if isSelecting {
                batchActionBar
            } else {
                bottomSettingsBar
            }
        }
        .sheet(item: $renaming) { recording in
            RenameSheet(model: model, recording: recording)
        }
        .sheet(isPresented: $isEditingVocabulary) {
            VocabularyEditorView(vocabulary: $model.vocabulary, showsDoneButton: true)
        }
        .alert(L10n.tr("일괄 태그 추가"), isPresented: $isAddingBatchTag) {
            TextField(L10n.tr("태그 이름"), text: $batchTagDraft)
            Button(L10n.tr("추가")) {
                let tag = batchTagDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                let ids = selectedIDs
                batchTagDraft = ""
                guard !tag.isEmpty, !ids.isEmpty else { return }
                Task {
                    await model.addTag(tag, toRecordingIDs: ids)
                    showBatchNotice(L10n.tr("batch.tagged.toast", ids.count))
                }
            }
            Button(L10n.tr("취소"), role: .cancel) { batchTagDraft = "" }
        } message: {
            Text(L10n.tr("batch.tag.prompt", selectedIDs.count))
        }
        .confirmationDialog(
            L10n.tr("batch.delete.confirmTitle", selectedIDs.count),
            isPresented: $isConfirmingBatchDelete,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("삭제"), role: .destructive) {
                let ids = selectedIDs
                selectedIDs.removeAll()
                isSelecting = false
                Task { await model.deleteRecordings(withIDs: ids) }
            }
            Button(L10n.tr("취소"), role: .cancel) {}
        }
        .onAppear {
            calendar.refreshUpcomingMeeting()
        }
    }

    // MARK: - Top Record & Import Header

    private var actionHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if model.phase.isRecordingOrPaused {
                    pauseResumeButton
                    primaryRecordButton
                } else {
                    primaryRecordButton
                    importMenuButton
                }
            }

            if model.phase.isRecordingOrPaused {
                AudioLevelMetersView(
                    levels: model.audioLevels,
                    showsSystemMeter: model.capturesSystemAudio,
                    isPaused: model.phase == .paused)
            }

            if let fraction = progressFraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var pauseResumeButton: some View {
        Button {
            Task { await model.togglePause() }
        } label: {
            Image(systemName: model.phase == .paused ? "play.fill" : "pause.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.phase == .paused ? Color.white : Color.primary)
                .frame(width: 36, height: 34)
                .background(
                    model.phase == .paused ? Color.orange : Color.secondary.opacity(0.22),
                    in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(model.phase == .paused ? L10n.tr("녹음 재개 (⌥⌘R)") : L10n.tr("녹음 일시정지 (⌥⌘R)"))
        .accessibilityLabel(model.phase == .paused ? L10n.tr("녹음 재개") : L10n.tr("녹음 일시정지"))
    }

    private var primaryRecordButton: some View {
        Button {
            Task {
                switch model.phase {
                case .idle: await model.startRecording()
                case .recording, .paused: await model.stopRecording()
                case .importing, .processing: break
                }
            }
        } label: {
            HStack(spacing: 7) {
                switch model.phase {
                case .idle:
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13, weight: .semibold))
                    Text(L10n.tr("녹음 시작"))
                        .font(.callout.weight(.semibold))
                case .recording:
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .bold))
                    Text(timecode(model.elapsed))
                        .font(.callout.weight(.semibold).monospacedDigit())
                    Text("· \(L10n.tr("중지"))")
                        .font(.callout.weight(.medium))
                case .paused:
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .bold))
                    Text(timecode(model.elapsed))
                        .font(.callout.weight(.semibold).monospacedDigit())
                    Text("· \(L10n.tr("일시정지"))")
                        .font(.caption.weight(.medium))
                case .importing(_, let fraction):
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.tr("가져오는 중 %d%%", Int(fraction * 100)))
                        .font(.callout.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                case .processing(let stage, let fraction):
                    ProgressView()
                        .controlSize(.small)
                    Text("\(stage.localizedDescription) \(Int(fraction * 100))%")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                }
            }
            .foregroundStyle(isBusyNonRecording ? Color.primary : Color.white)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .background(recordButtonBackground, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(isBusyNonRecording)
        .accessibilityLabel(model.phase.isRecordingOrPaused ? L10n.tr("녹음 중지") : L10n.tr("녹음 시작"))
        .help(model.phase.isRecordingOrPaused ? L10n.tr("녹음 중지 (⌘R)") : L10n.tr("녹음 시작 (⌘R)"))
    }

    private var recordButtonBackground: Color {
        switch model.phase {
        case .idle: return Color.accentColor
        case .recording: return Color.red
        case .paused: return Color.red.opacity(0.72)
        case .importing, .processing: return Color.secondary.opacity(0.18)
        }
    }

    private var isBusyNonRecording: Bool {
        switch model.phase {
        case .importing, .processing: return true
        case .idle, .recording, .paused: return false
        }
    }

    private var importMenuButton: some View {
        Menu {
            Button {
                let urls = MediaImportPanel.chooseFiles()
                guard !urls.isEmpty else { return }
                Task { await model.importFiles(at: urls) }
            } label: {
                Label(L10n.tr("오디오·비디오 파일 가져오기…"), systemImage: "square.and.arrow.down")
            }

            Button {
                windowState.isShowingVoiceMemos = true
            } label: {
                Label(L10n.tr("Apple 음성 메모에서 가져오기…"), systemImage: "waveform.circle")
            }

            Button {
                windowState.showURLPrompt()
            } label: {
                Label(L10n.tr("영상 링크에서 가져오기…"), systemImage: "link")
            }
            .disabled(!model.isYouTubeToolAvailable)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.phase.isBusy)
        .help(L10n.tr("파일 또는 영상 링크 가져오기"))
        .accessibilityLabel(L10n.tr("가져오기"))
    }

    // MARK: - Conditional Status Strips (hidden when idle & healthy)

    @ViewBuilder
    private var statusBanners: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.phase == .idle, !model.orphanedRecordings.isEmpty {
                ForEach(model.orphanedRecordings) { orphan in
                    crashRecoveryCard(orphan)
                }
            }

            if let notice = model.autoStopNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Text(notice)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button {
                        model.dismissAutoStopNotice()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            }

            if model.phase == .idle, let detected = meetingMonitor.detectedApp {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "video.badge.waveform")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text(L10n.tr("meetingDetector.banner.title", detected.displayName))
                            .font(.caption.weight(.semibold))
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button {
                            meetingMonitor.dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("무시"))
                    }
                    HStack(spacing: 6) {
                        Button(L10n.tr("녹음 시작")) {
                            meetingMonitor.acceptAndStartRecording()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        Button(L10n.tr("무시")) {
                            meetingMonitor.dismiss()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if model.phase == .idle, let upcoming = calendar.upcomingMeeting {
                sidebarUpcomingMeetingCard(upcoming)
            }

            if model.phase == .recording && model.showsLiveCaptions {
                VStack(alignment: .leading, spacing: 3) {
                    Label(L10n.tr("실시간 캡션"), systemImage: "captions.bubble")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(model.liveCaption.isEmpty ? L10n.tr("듣고 있습니다…") : model.liveCaption)
                        .font(.caption)
                        .foregroundStyle(model.liveCaption.isEmpty ? .secondary : .primary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(
                            reduceMotion ? nil : .easeOut(duration: 0.15), value: model.liveCaption)
                }
                .padding(8)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }

            if model.phase == .idle, let error = model.modelErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(L10n.tr("모델 준비 실패"))
                        .font(.caption)
                        .lineLimit(1)
                        .help(error)
                    Spacer(minLength: 0)
                    Button(L10n.tr("재시도")) {
                        Task { await model.prepareModels() }
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
            } else if model.phase == .idle, !model.modelsReady {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.tr("음성 모델 준비 중…"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
            }

            if dictation.session.isRunning {
                Label(dictationStatus, systemImage: "waveform.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
            } else if let notice = dictation.clipboardNotice {
                Label(notice, systemImage: "doc.on.clipboard")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
            }

            if model.isImportingFromWatchFolder {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.tr("감시 폴더에서 가져오는 중…"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, hasVisibleStatusBanner ? 8 : 0)
    }

    private var hasVisibleStatusBanner: Bool {
        (model.phase == .idle && !model.orphanedRecordings.isEmpty)
            || model.autoStopNotice != nil
            || (model.phase == .idle && meetingMonitor.detectedApp != nil)
            || (model.phase == .idle && calendar.upcomingMeeting != nil)
            || (model.phase == .recording && model.showsLiveCaptions)
            || (model.phase == .idle && !model.modelsReady)
            || dictation.session.isRunning
            || dictation.clipboardNotice != nil
            || model.isImportingFromWatchFolder
    }

    private func crashRecoveryCard(_ orphan: OrphanedRecording) -> some View {
        let mins = Int(orphan.estimatedDuration) / 60
        let secs = Int(orphan.estimatedDuration) % 60
        let durLabel =
            mins > 0
            ? L10n.tr("%d분 %02d초", mins, secs)
            : L10n.tr("insights.secondsShort", secs)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "bandage.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text(L10n.tr("recovery.banner.title", durLabel))
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            Text(orphan.createdAt, format: .dateTime.month().day().hour().minute())
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Button(L10n.tr("recovery.banner.recover")) {
                    Task { await model.recoverOrphanedRecording(orphan) }
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                Button(L10n.tr("삭제"), role: .destructive) {
                    model.discardOrphanedRecording(orphan)
                }
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
    }

    private func sidebarUpcomingMeetingCard(_ meeting: CalendarMeeting) -> some View {
        let now = Date()
        let timeLabel: String = {
            if meeting.isInProgress(at: now) { return L10n.tr("진행 중") }
            let timeStr = meeting.startDate.formatted(date: .omitted, time: .shortened)
            let mins = max(1, Int(ceil(meeting.startDate.timeIntervalSince(now) / 60)))
            return mins < 60 ? L10n.tr("calendar.upcoming.inMinutes", timeStr, mins) : timeStr
        }()
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(timeLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(meeting.isInProgress(at: now) ? Color.red : Color.accentColor)
                }
                Text(meeting.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(L10n.tr("녹음")) {
                Task { await model.startRecording(forCalendarMeeting: meeting) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private var dictationStatus: String {
        switch dictation.session.state {
        case .idle: return ""
        case .recording: return L10n.tr("받아쓰는 중… (F5로 종료)")
        case .transcribing: return L10n.tr("받아쓰기 변환 중…")
        case .inserting: return L10n.tr("입력 중…")
        }
    }

    // MARK: - Search & Date-Grouped Recordings List

    private var searchField: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                TextField(L10n.tr("검색"), text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("검색어 지우기"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))

            if !model.recordings.isEmpty {
                Button {
                    isSelecting.toggle()
                    if !isSelecting { selectedIDs.removeAll() }
                } label: {
                    Image(systemName: isSelecting ? "checkmark.circle.fill" : "checklist")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelecting ? Color.white : Color.secondary)
                        .frame(width: 28, height: 28)
                        .background(
                            isSelecting
                                ? AnyShapeStyle(Color.accentColor)
                                : AnyShapeStyle(.quaternary.opacity(0.45)),
                            in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help(isSelecting ? L10n.tr("선택 모드 종료") : L10n.tr("여러 녹음 선택"))
                .accessibilityLabel(L10n.tr("여러 녹음 선택"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var dashboardHubBar: some View {
        HStack(spacing: 5) {
            Button {
                windowState.isShowingCrossMeetingAsk = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.tr("sidebar.hub.askAll"))
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .padding(.horizontal, 4)
                .background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("전체 회의에 질문하기 (⇧⌘K)"))
            .accessibilityLabel(L10n.tr("전체 회의에 질문하기"))

            Button {
                windowState.isShowingActionItems = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checklist.checked")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(
                            model.openActionItemCount > 0 ? Color.accentColor : Color.secondary)
                    Text(L10n.tr("sidebar.hub.tasks"))
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    if model.openActionItemCount > 0 {
                        Text("\(min(model.openActionItemCount, 99))")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: .capsule)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .padding(.horizontal, 4)
                .background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("전체 액션 아이템 (⇧⌘T)"))
            .accessibilityLabel(L10n.tr("전체 액션 아이템"))

            Button {
                windowState.isShowingWeeklyDashboard = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chart.bar.doc.horizontal")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.secondary)
                    Text(L10n.tr("sidebar.hub.weekly"))
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .padding(.horizontal, 4)
                .background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("weekly.tooltip"))
            .accessibilityLabel(L10n.tr("weekly.sheet.title"))
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 7)
    }

    private var filterChipsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                if model.hasPinnedRecordings {
                    Button {
                        model.showsPinnedOnly.toggle()
                    } label: {
                        Label(
                            L10n.tr("고정됨"),
                            systemImage: model.showsPinnedOnly ? "pin.fill" : "pin"
                        )
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .foregroundStyle(
                                model.showsPinnedOnly ? Color.white : Color.secondary
                            )
                            .background(
                                model.showsPinnedOnly
                                    ? AnyShapeStyle(Color.orange)
                                    : AnyShapeStyle(.quaternary.opacity(0.45)),
                                in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("고정된 녹음만 보기"))
                }

                ForEach(model.allTags, id: \.self) { tag in
                    let isSelected =
                        model.selectedTagFilter?.localizedCaseInsensitiveCompare(tag)
                        == .orderedSame
                    Button {
                        model.selectedTagFilter = isSelected ? nil : tag
                    } label: {
                        Text("#\(tag)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .foregroundStyle(isSelected ? Color.white : Color.secondary)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(Color.accentColor)
                                    : AnyShapeStyle(.quaternary.opacity(0.45)),
                                in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var recordingsList: some View {
        if groupedSections.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: model.hasActiveFilter ? "magnifyingglass" : "waveform")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text(
                    model.hasActiveFilter
                        ? L10n.tr("일치하는 녹음이 없습니다") : L10n.tr("저장된 녹음이 없습니다")
                )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if model.hasActiveFilter {
                    Button(L10n.tr("필터 초기화")) {
                        model.searchQuery = ""
                        model.selectedTagFilter = nil
                        model.showsPinnedOnly = false
                    }
                    .controlSize(.small)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else if isSelecting {
            List {
                ForEach(groupedSections) { section in
                    Section(section.title) {
                        ForEach(section.recordings) { recording in
                            selectableRecordingRow(recording)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        } else {
            List(selection: $model.selectedRecordingID) {
                ForEach(groupedSections) { section in
                    Section(section.title) {
                        ForEach(section.recordings) { recording in
                            RecordingRow(recording: recording)
                                .tag(recording.id)
                                .contextMenu {
                                    Button(recording.pinned ? L10n.tr("고정 해제") : L10n.tr("상단에 고정")) {
                                        Task { await model.togglePinned(recording) }
                                    }
                                    Button(L10n.tr("이름 바꾸기…")) {
                                        renaming = recording
                                    }
                                    Divider()
                                    Button(L10n.tr("삭제"), role: .destructive) {
                                        windowState.pendingDeleteRecording = recording
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func selectableRecordingRow(_ recording: Recording) -> some View {
        let checked = selectedIDs.contains(recording.id)
        return Button {
            if checked {
                selectedIDs.remove(recording.id)
            } else {
                selectedIDs.insert(recording.id)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                RecordingRow(recording: recording)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var batchActionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button(
                    selectedIDs.count == model.filteredRecordings.count
                        ? L10n.tr("선택 해제") : L10n.tr("전체 선택")
                ) {
                    if selectedIDs.count == model.filteredRecordings.count {
                        selectedIDs.removeAll()
                    } else {
                        selectedIDs = Set(model.filteredRecordings.map(\.id))
                    }
                }
                .controlSize(.mini)

                Spacer(minLength: 0)

                Text(L10n.tr("%d개 선택", selectedIDs.count))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button {
                    batchTagDraft = ""
                    isAddingBatchTag = true
                } label: {
                    Image(systemName: "tag")
                }
                .help(L10n.tr("일괄 태그 추가"))
                .disabled(selectedIDs.isEmpty)

                Button {
                    batchExportMarkdown()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .help(L10n.tr("선택 항목 Markdown 내보내기"))
                .disabled(selectedIDs.isEmpty)

                Button {
                    let ids = selectedIDs
                    Task {
                        let count = await model.compressRecordings(withIDs: ids)
                        showBatchNotice(
                            count > 0
                                ? L10n.tr("batch.compressed.toast", count)
                                : L10n.tr("batch.nothingToCompress.toast"))
                    }
                } label: {
                    Image(systemName: "archivebox")
                }
                .help(L10n.tr("선택 항목 오디오 압축 (.m4a)"))
                .disabled(selectedIDs.isEmpty || model.phase.isBusy)

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    isConfirmingBatchDelete = true
                } label: {
                    Image(systemName: "trash")
                }
                .help(L10n.tr("선택 항목 삭제"))
                .disabled(selectedIDs.isEmpty || model.phase.isBusy)

                Button(L10n.tr("완료")) {
                    selectedIDs.removeAll()
                    isSelecting = false
                }
                .controlSize(.small)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func batchExportMarkdown() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("내보내기")
        panel.message = L10n.tr("batch.export.panelMessage")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let ids = selectedIDs
        Task {
            let count = await model.exportRecordings(withIDs: ids, toFolder: folder)
            showBatchNotice(L10n.tr("batch.exported.toast", count))
        }
    }

    private func showBatchNotice(_ message: String) {
        windowState.showToast(message)
    }

    // MARK: - Bottom Compact Settings Bar

    private var bottomSettingsBar: some View {
        HStack(spacing: 6) {
            Button {
                isShowingQuickSettings.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(
                        systemName: model.meetingMode.capturesSystemAudio
                            ? "video.fill" : "person.2.fill"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    Text(quickSummaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("녹음·전사 빠른 설정"))
            .popover(isPresented: $isShowingQuickSettings, arrowEdge: .top) {
                QuickRecordingSettingsPopover(
                    model: model,
                    onOpenVocabulary: {
                        isShowingQuickSettings = false
                        isEditingVocabulary = true
                    })
            }

            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("설정 (⌘,)"))
            .accessibilityLabel(L10n.tr("설정"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var quickSummaryText: String {
        let mode: String = switch model.meetingMode {
        case .remote: L10n.tr("화상")
        case .inPerson: L10n.tr("대면")
        case .soloNote: L10n.tr("메모")
        }
        let lang = RecorderViewModel.displayName(for: Locale(identifier: model.localeIdentifier))
        let engine =
            model.transcriptionEngine.displayName
            .split(separator: " ")
            .first
            .map(String.init) ?? model.transcriptionEngine.displayName
        return "\(mode) · \(lang) · \(engine)"
    }

    private var progressFraction: Double? {
        switch model.phase {
        case .importing(_, let fraction), .processing(_, let fraction): return fraction
        case .idle, .recording, .paused: return nil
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

// MARK: - Quick Recording Settings Popover

private struct QuickRecordingSettingsPopover: View {
    @Bindable var model: RecorderViewModel
    let onOpenVocabulary: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("녹음·전사 설정"))
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text(L10n.tr("회의 유형"))
                        .foregroundStyle(.secondary)
                    Picker(L10n.tr("회의 유형"), selection: $model.meetingMode) {
                        ForEach(MeetingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                GridRow {
                    Text(L10n.tr("마이크"))
                        .foregroundStyle(.secondary)
                    Picker(L10n.tr("마이크"), selection: $model.selectedMicrophoneUID) {
                        Text(L10n.tr("시스템 기본값")).tag("")
                        ForEach(model.availableMicrophones) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                if model.meetingMode.capturesSystemAudio {
                    GridRow {
                        Text(L10n.tr("시스템 오디오"))
                            .foregroundStyle(.secondary)
                        Picker(
                            L10n.tr("시스템 오디오"), selection: $model.selectedSystemAudioAppBundleID
                        ) {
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
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                GridRow {
                    Text(L10n.tr("언어"))
                        .foregroundStyle(.secondary)
                    if model.availableLocales.isEmpty {
                        Text(L10n.tr("불러오는 중…")).foregroundStyle(.secondary)
                    } else {
                        Picker(L10n.tr("언어"), selection: $model.localeIdentifier) {
                            ForEach(model.availableLocales, id: \.identifier) { locale in
                                Text(RecorderViewModel.displayName(for: locale))
                                    .tag(locale.identifier(.bcp47))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                if model.meetingMode.diarizesMicrophoneTrack || model.meetingMode.capturesSystemAudio
                {
                    GridRow {
                        Text(L10n.tr("참석자 수"))
                            .foregroundStyle(.secondary)
                        Picker(L10n.tr("참석자 수"), selection: $model.expectedSpeakers) {
                            Text(L10n.tr("자동")).tag(0)
                            ForEach(2...12, id: \.self) { count in
                                Text(L10n.tr("%d명", count)).tag(count)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }

                GridRow {
                    Text(L10n.tr("전사 엔진"))
                        .foregroundStyle(.secondary)
                    Picker(L10n.tr("전사 엔진"), selection: $model.transcriptionEngine) {
                        ForEach(TranscriptionEngine.allCases) { engine in
                            Text(engine.displayName).tag(engine)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .font(.callout)
            .disabled(model.phase.isBusy)

            Divider()

            let vocabCount =
                model.vocabulary.phrases.count + model.vocabulary.activeReplacements.count
            HStack {
                Button {
                    onOpenVocabulary()
                } label: {
                    Label(
                        vocabCount > 0
                            ? L10n.tr("사용자 사전 (%d)", vocabCount) : L10n.tr("사용자 사전…"),
                        systemImage: "character.book.closed")
                }
                .controlSize(.small)

                Spacer()

                SettingsLink {
                    Text(L10n.tr("모든 설정…"))
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear {
            model.refreshMicrophones()
            model.refreshAudioApps()
        }
    }
}

// MARK: - Live 2-Channel Audio Level Meter

/// Compact dual-channel level bars shown beneath the record button while capturing so the user
/// can verify at a glance that both microphone and system audio are live.
private struct AudioLevelMetersView: View {
    let levels: AudioLevels
    let showsSystemMeter: Bool
    let isPaused: Bool

    var body: some View {
        VStack(spacing: 4) {
            meterRow(label: L10n.tr("마이크"), level: isPaused ? 0 : levels.microphone, tint: .accentColor)
            if showsSystemMeter {
                meterRow(label: L10n.tr("시스템"), level: isPaused ? 0 : levels.system, tint: .green)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 7))
    }

    private func meterRow(label: String, level: Float, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                    Capsule()
                        .fill(level > 0.85 ? Color.orange : tint)
                        .frame(width: max(2, geo.size.width * CGFloat(level)))
                        .animation(.linear(duration: 0.08), value: level)
                }
            }
            .frame(height: 5)
        }
    }
}

// MARK: - Date-Grouped Sections & Compact Row

private struct RecordingSection: Identifiable {
    let id: String
    let title: String
    let recordings: [Recording]

    static func group(_ recordings: [Recording], now: Date = Date()) -> [RecordingSection] {
        let sorted = recordings.sorted { $0.createdAt > $1.createdAt }
        let calendar = Calendar.current

        var pinned: [Recording] = []
        var today: [Recording] = []
        var yesterday: [Recording] = []
        var thisWeek: [Recording] = []
        var thisMonth: [Recording] = []
        var older: [Recording] = []

        for item in sorted {
            if item.pinned {
                pinned.append(item)
            } else if calendar.isDateInToday(item.createdAt) {
                today.append(item)
            } else if calendar.isDateInYesterday(item.createdAt) {
                yesterday.append(item)
            } else if calendar.isDate(item.createdAt, equalTo: now, toGranularity: .weekOfYear) {
                thisWeek.append(item)
            } else if calendar.isDate(item.createdAt, equalTo: now, toGranularity: .month) {
                thisMonth.append(item)
            } else {
                older.append(item)
            }
        }

        let buckets: [(String, String, [Recording])] = [
            ("pinned", L10n.tr("고정됨"), pinned),
            ("today", L10n.tr("오늘"), today),
            ("yesterday", L10n.tr("어제"), yesterday),
            ("week", L10n.tr("이번 주"), thisWeek),
            ("month", L10n.tr("이번 달"), thisMonth),
            ("older", L10n.tr("이전"), older),
        ]

        return buckets.compactMap { id, title, items in
            items.isEmpty ? nil : RecordingSection(id: id, title: title, recordings: items)
        }
    }
}

private struct RecordingRow: View {
    let recording: Recording

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if recording.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                Text(recording.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !(recording.notes ?? []).isEmpty {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help(L10n.tr("AI 노트 있음"))
                }
                if !(recording.translations ?? []).isEmpty {
                    Image(systemName: "character.bubble")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help(L10n.tr("번역 있음"))
                }
            }

            Text(previewText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 5) {
                Text(dateLabel)
                Text("·")
                Text(durationText)
                    .monospacedDigit()
                if !recording.speakers.isEmpty {
                    Text("· \(L10n.tr("%d명", recording.speakers.count))")
                }
                if !recording.tagList.isEmpty {
                    Text("·")
                    Text(
                        recording.tagList.prefix(2).map { "#\($0)" }.joined(separator: " ")
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        // One stop per row under VoiceOver instead of several.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var previewText: String {
        if let first = recording.segments.first(where: {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return first.text
        }
        return L10n.tr("전사 없음")
    }

    private var dateLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(recording.createdAt) {
            return recording.createdAt.formatted(
                Date.FormatStyle.dateTime.hour().minute().locale(L10n.activeLocale))
        }
        return recording.createdAt.formatted(
            Date.FormatStyle.dateTime.month().day().hour().minute().locale(L10n.activeLocale))
    }

    private var accessibilityText: String {
        var parts = [recording.title, dateLabel, durationText]
        if !recording.speakers.isEmpty {
            parts.append(L10n.tr("참석자 %d명", recording.speakers.count))
        } else if recording.segments.isEmpty {
            parts.append(L10n.tr("전사 없음"))
        }
        return parts.joined(separator: ", ")
    }

    private var durationText: String {
        let total = Int(recording.duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Empty Detail State

private struct EmptyDetailView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var windowState: WindowState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.circle")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.tertiary)

            VStack(spacing: 6) {
                Text(
                    model.recordings.isEmpty
                        ? L10n.tr("첫 녹음을 시작해 보세요") : L10n.tr("녹음을 선택하세요")
                )
                    .font(.title3.weight(.semibold))
                Text(L10n.tr("녹음 버튼을 누르거나 오디오·비디오 파일을 이 창으로 끌어다 놓으세요."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await model.startRecording() }
                } label: {
                    Label(L10n.tr("녹음 시작"), systemImage: "mic.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.phase.isBusy)

                Button {
                    let urls = MediaImportPanel.chooseFiles()
                    guard !urls.isEmpty else { return }
                    Task { await model.importFiles(at: urls) }
                } label: {
                    Label(L10n.tr("파일 가져오기"), systemImage: "square.and.arrow.down")
                }
                .disabled(model.phase.isBusy)

                Button {
                    windowState.isShowingVoiceMemos = true
                } label: {
                    Label(L10n.tr("empty.voiceMemos"), systemImage: "waveform.circle")
                }
                .disabled(model.phase.isBusy)
            }

            if !model.modelsReady && model.modelErrorMessage == nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(L10n.tr("음성 모델 준비 중…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.4), in: .capsule)
            }

            HStack(spacing: 14) {
                shortcutHint("⌘R", label: L10n.tr("empty.shortcut.record"))
                shortcutHint("⌘M", label: L10n.tr("empty.shortcut.bookmark"))
                shortcutHint("⇧⌘K", label: L10n.tr("empty.shortcut.askAll"))
            }
            .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shortcutHint(_ key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Rename Sheet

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
            Text(L10n.tr("녹음 이름 바꾸기"))
                .font(.headline)
            TextField(L10n.tr("제목"), text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 320)
                .focused($isDraftFocused)
                .onSubmit(save)
            HStack {
                Spacer()
                Button(L10n.tr("취소")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("저장"), action: save)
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
