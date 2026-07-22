import SwiftUI
import VoiceLogCore

struct ContentView: View {
    @Bindable var model: RecorderViewModel

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
        } detail: {
            if let recording = model.selectedRecording {
                TranscriptView(model: model, recording: recording)
            } else {
                ContentUnavailableView(
                    "녹음을 선택하세요",
                    systemImage: "waveform",
                    description: Text("왼쪽에서 녹음을 고르거나 새로 녹음을 시작하세요."))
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
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    @Bindable var model: RecorderViewModel

    var body: some View {
        VStack(spacing: 0) {
            RecorderPanel(model: model)
            Divider()
            recordingList
        }
    }

    private var recordingList: some View {
        List(selection: $model.selectedRecordingID) {
            if model.recordings.isEmpty {
                Text("저장된 녹음이 없습니다.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            ForEach(model.recordings) { recording in
                RecordingRow(recording: recording)
                    .tag(recording.id)
                    .contextMenu {
                        Button("삭제", role: .destructive) {
                            Task { await model.delete(recording) }
                        }
                    }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct RecordingRow: View {
    let recording: Recording

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(recording.title)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(durationText)
                if !recording.speakers.isEmpty {
                    Text("· 화자 \(recording.speakers.count)명")
                } else if recording.segments.isEmpty {
                    Text("· 전사 없음")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var durationText: String {
        let total = Int(recording.duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Recorder controls

private struct RecorderPanel: View {
    @Bindable var model: RecorderViewModel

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

            if case .processing(_, let fraction) = model.phase {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            }

            settings
        }
        .padding(14)
    }

    private var recordButton: some View {
        Button {
            Task {
                switch model.phase {
                case .idle: await model.startRecording()
                case .recording: await model.stopRecording()
                case .processing: break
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
        }
        .font(.callout)
        .disabled(model.phase.isBusy)
        .toggleStyle(.checkbox)
    }

    private var isProcessing: Bool {
        if case .processing = model.phase { return true }
        return false
    }

    private var statusTitle: String {
        switch model.phase {
        case .idle: return "대기 중"
        case .recording: return timecode(model.elapsed)
        case .processing(let stage, _): return stage.localizedDescription
        }
    }

    private var statusDetail: String {
        switch model.phase {
        case .idle:
            return model.modelsReady ? "녹음할 준비가 되었습니다." : "모델을 내려받는 중입니다…"
        case .recording:
            var tracks = ["마이크"]
            if model.capturesSystemAudio { tracks.append("시스템 오디오") }
            return "녹음 중 · " + tracks.joined(separator: " + ")
        case .processing(_, let fraction):
            return "\(Int(fraction * 100))% 완료"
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
