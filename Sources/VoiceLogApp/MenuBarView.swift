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
            .accessibilityLabel("VoiceLog 녹음 중 \(Self.timecode(model.elapsed))")
        case .paused:
            HStack(spacing: 4) {
                Image(systemName: "pause.circle.fill")
                Text(Self.timecode(model.elapsed))
                    .monospacedDigit()
            }
            .accessibilityLabel("VoiceLog 일시정지 \(Self.timecode(model.elapsed))")
        case .importing(_, let fraction), .processing(_, let fraction):
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                Text("\(Int(fraction * 100))%")
                    .monospacedDigit()
            }
            .accessibilityLabel("VoiceLog 처리 중 \(Int(fraction * 100))%")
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            controls
            if !recentRecordings.isEmpty {
                Divider()
                recentSection
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 280)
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
        case .idle: ("대기 중", .secondary)
        case .recording: ("녹음 중", .red)
        case .paused: ("일시정지", .orange)
        case .importing: ("가져오는 중", .accentColor)
        case .processing: ("처리 중", .accentColor)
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
                Picker("회의 유형", selection: $model.meetingMode) {
                    ForEach(MeetingMode.allCases) { mode in
                        Text(mode == .remote ? "화상 회의" : "대면 회의").tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button {
                    Task { await model.startRecording() }
                } label: {
                    Label("녹음 시작", systemImage: "mic.fill")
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
                    Text(model.meetingMode == .remote ? "화상 회의" : "대면 회의")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 4) {
                    levelBar(
                        label: "마이크",
                        level: model.phase == .paused ? 0 : model.audioLevels.microphone,
                        tint: .accentColor)
                    if model.capturesSystemAudio {
                        levelBar(
                            label: "시스템",
                            level: model.phase == .paused ? 0 : model.audioLevels.system,
                            tint: .green)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await model.togglePause() }
                    } label: {
                        Label(
                            model.phase == .paused ? "재개" : "일시정지",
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
                        Label("중지", systemImage: "stop.fill")
                            .font(.callout.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .foregroundStyle(Color.white)
                            .background(Color.red, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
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
            Text("최근 녹음")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(recentRecordings) { recording in
                Button {
                    model.selectedRecordingID = recording.id
                    focusMainWindow()
                } label: {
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
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button("VoiceLog 열기") {
                focusMainWindow()
            }
            .buttonStyle(.plain)
            .font(.callout)

            Spacer()

            Button("종료") {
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
