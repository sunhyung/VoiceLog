import SwiftUI
import VoiceLogCore

/// Trims leading and trailing dead air from a recording's audio tracks and shifts all transcript,
/// bookmark, and chapter timestamps to stay aligned.
struct AudioTrimSheet: View {
    @Bindable var model: RecorderViewModel
    let recording: Recording
    let onCompleted: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var startTime: TimeInterval = 0
    @State private var endTime: TimeInterval = 0
    @State private var isTrimming = false
    @State private var errorMessage: String?

    private var totalDuration: TimeInterval { max(1, recording.duration) }
    private var keptDuration: TimeInterval { max(0, endTime - startTime) }
    private var removedDuration: TimeInterval { max(0, totalDuration - keptDuration) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "scissors")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("trim.sheet.title"))
                        .font(.headline)
                    Text(L10n.tr("trim.sheet.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.tr("trim.start"))
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text(timecode(startTime))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { startTime },
                        set: { newVal in
                            startTime = min(newVal, max(0, endTime - 1))
                        }),
                    in: 0...totalDuration)

                HStack {
                    Text(L10n.tr("trim.end"))
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text(timecode(endTime))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { endTime },
                        set: { newVal in
                            endTime = max(newVal, min(totalDuration, startTime + 1))
                        }),
                    in: 0...totalDuration)
            }

            HStack(spacing: 12) {
                Label(L10n.tr("trim.kept", timecode(keptDuration)), systemImage: "waveform")
                    .font(.caption.monospacedDigit())
                Spacer()
                if removedDuration >= 1 {
                    Text(L10n.tr("trim.removed", timecode(removedDuration)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }
            .padding(10)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button(L10n.tr("trim.reset")) {
                    startTime = 0
                    endTime = totalDuration
                }
                .disabled(startTime == 0 && abs(endTime - totalDuration) < 0.5)
                Spacer()
                Button(L10n.tr("취소")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    applyTrim()
                } label: {
                    if isTrimming {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(L10n.tr("trim.apply"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    isTrimming || keptDuration < 1
                        || (startTime < 0.5 && (totalDuration - endTime) < 0.5))
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            startTime = 0
            endTime = totalDuration
        }
    }

    private func applyTrim() {
        isTrimming = true
        errorMessage = nil
        Task {
            let ok = await model.trimRecording(recording, start: startTime, end: endTime)
            isTrimming = false
            if ok {
                onCompleted()
                dismiss()
            } else {
                errorMessage = model.errorMessage ?? L10n.tr("trim.error.failed")
            }
        }
    }

    private func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, mins, secs)
            : String(format: "%02d:%02d", mins, secs)
    }
}
