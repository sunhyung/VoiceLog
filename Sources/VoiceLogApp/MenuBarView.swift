import AppKit
import SwiftUI
import VoiceLogCore

/// Compact status item shown in the macOS menu bar.
///
/// Quiet icon while idle; switches to a live monospaced timer while recording or paused, and
/// a progress percentage while transcribing, so the user can keep an eye on a meeting even
/// when the main window is hidden behind a call.
struct MenuBarLabelView: View {
    @Bindable var model: RecorderViewModel

    var body: some View {
        switch model.phase {
        case .idle:
            Image(systemName: "waveform")
                .accessibilityLabel("VoiceLog")
        case .recording:
            HStack(spacing: 4) {
                Image(systemName: "record.circle.fill")
                Text(Self.timecode(model.elapsed))
                    .monospacedDigit()
            }
            .accessibilityLabel(L10n.tr("VoiceLog 녹음 중 %@", Self.timecode(model.elapsed)))
        case .paused:
            HStack(spacing: 4) {
                Image(systemName: "pause.circle.fill")
                Text(Self.timecode(model.elapsed))
                    .monospacedDigit()
            }
            .accessibilityLabel(L10n.tr("VoiceLog 일시정지 %@", Self.timecode(model.elapsed)))
        case .importing(_, let fraction), .processing(_, let fraction):
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                Text("\(Int(fraction * 100))%")
                    .monospacedDigit()
            }
            .accessibilityLabel(L10n.tr("VoiceLog 처리 중 %d%%", Int(fraction * 100)))
        }
    }

    static func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}

/// Quick-control popover opened from the macOS menu bar item.
struct MenuBarPopoverView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var meetingMonitor: MeetingMonitor
    @Bindable var calendar: CalendarService
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.phase == .idle, let app = meetingMonitor.detectedApp {
                detectedCallBanner(for: app)
            }
            if model.phase == .idle, let upcoming = calendar.upcomingMeeting {
                upcomingMeetingCard(for: upcoming)
            }
            controls
            if !recentRecordings.isEmpty {
                Divider()
                recentSection
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 320)
        .onAppear {
            calendar.refreshUpcomingMeeting()
        }
    }

    private func upcomingMeetingCard(for meeting: CalendarMeeting) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(upcomingTimeLabel(for: meeting))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(meeting.isInProgress() ? Color.red : Color.accentColor)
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
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func upcomingTimeLabel(for meeting: CalendarMeeting) -> String {
        let now = Date()
        if meeting.isInProgress(at: now) {
            return L10n.tr("진행 중")
        }
        let timeStr = meeting.startDate.formatted(date: .omitted, time: .shortened)
        let mins = max(1, Int(ceil(meeting.startDate.timeIntervalSince(now) / 60)))
        if mins < 60 {
            return L10n.tr("calendar.upcoming.inMinutes", timeStr, mins)
        }
        return timeStr
    }

    private func detectedCallBanner(for app: DetectedCallApp) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "video.badge.waveform")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(L10n.tr("meetingDetector.banner.title", app.displayName))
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
            Button {
                meetingMonitor.acceptAndStartRecording()
            } label: {
                Label(L10n.tr("녹음 시작"), systemImage: "mic.fill")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .foregroundStyle(Color.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Label("VoiceLog", systemImage: "waveform")
                .font(.headline)
            Spacer(minLength: 0)
            statusBadge
        }
    }

    private var statusBadge: some View {
        let (title, color): (String, Color) = switch model.phase {
        case .idle: (L10n.tr("대기 중"), .secondary)
        case .recording: (L10n.tr("녹음 중"), .red)
        case .paused: (L10n.tr("일시정지"), .orange)
        case .importing: (L10n.tr("가져오는 중"), .accentColor)
        case .processing: (L10n.tr("처리 중"), .accentColor)
        }
        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: .capsule)
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        switch model.phase {
        case .idle:
            VStack(spacing: 8) {
                Picker(L10n.tr("회의 유형"), selection: $model.meetingMode) {
                    ForEach(MeetingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()

                Button {
                    Task { await model.startRecording() }
                } label: {
                    Label(L10n.tr("녹음 시작"), systemImage: "mic.fill")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .foregroundStyle(Color.white)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }

        case .recording, .paused:
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(MenuBarLabelView.timecode(model.elapsed))
                        .font(.title2.weight(.semibold).monospacedDigit())
                    Spacer()
                    Text(model.meetingMode.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 4) {
                    levelBar(
                        label: L10n.tr("마이크"),
                        level: model.phase == .paused ? 0 : model.audioLevels.microphone,
                        tint: .accentColor)
                    if model.capturesSystemAudio {
                        levelBar(
                            label: L10n.tr("시스템"),
                            level: model.phase == .paused ? 0 : model.audioLevels.system,
                            tint: .green)
                    }
                }

                if let warning = model.healthWarning {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: warning.systemImage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(warning.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                            Text(warning.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(7)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await model.togglePause() }
                    } label: {
                        Label(
                            model.phase == .paused ? L10n.tr("재개") : L10n.tr("일시정지"),
                            systemImage: model.phase == .paused ? "play.fill" : "pause.fill"
                        )
                        .font(.callout.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .foregroundStyle(model.phase == .paused ? Color.white : Color.primary)
                        .background(
                            model.phase == .paused ? Color.orange : Color.secondary.opacity(0.2),
                            in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await model.stopRecording() }
                    } label: {
                        Label(L10n.tr("중지"), systemImage: "stop.fill")
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .foregroundStyle(Color.white)
                            .background(Color.red, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    model.addLiveBookmark()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(
                            model.liveBookmarks.isEmpty
                                ? L10n.tr("북마크 찍기 (⌘M)")
                                : L10n.tr("북마크 찍기 (%d)", model.liveBookmarks.count)
                        )
                        .font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

        case .importing(let filename, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(filename)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(fraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            }

        case .processing(let stage, let fraction):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(stage.localizedDescription)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(fraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            }
        }
    }

    private func levelBar(label: String, level: Float, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(level > 0.85 ? Color.orange : tint)
                        .frame(width: max(2, geo.size.width * CGFloat(level)))
                        .animation(.linear(duration: 0.08), value: level)
                }
            }
            .frame(height: 5)
        }
    }

    // MARK: - Recent Recordings

    private var recentRecordings: [Recording] {
        Array(model.recordings.sorted { $0.createdAt > $1.createdAt }.prefix(3))
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.tr("최근 녹음"))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(recentRecordings) { recording in
                MenuBarRecentRow(recording: recording) {
                    model.selectedRecordingID = recording.id
                    focusMainWindow()
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button(L10n.tr("VoiceLog 열기")) {
                focusMainWindow()
            }
            .buttonStyle(.plain)
            .font(.callout)

            Spacer()

            Button(L10n.tr("종료")) {
                NSApp.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func focusMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: {
            $0.canBecomeMain && !$0.className.contains("StatusBar")
        }) {
            existing.deminiaturize(nil)
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}

private struct MenuBarRecentRow: View {
    let recording: Recording
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 6) {
                if recording.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                Text(recording.title)
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(MenuBarLabelView.timecode(recording.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                isHovered ? Color.primary.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
