import AppKit
import SwiftUI
import VoiceLogCore

/// Weekly / monthly local meeting analytics dashboard (`⇧⌘W`) with 1-click AI status report generation.
struct WeeklyDashboardSheet: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    let onSelectRecording: (Recording.ID) -> Void

    @Environment(\.dismiss) private var dismiss

    enum WindowOption: Int, CaseIterable, Identifiable {
        case week = 7
        case month = 30
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .week: return L10n.tr("weekly.window.7days")
            case .month: return L10n.tr("weekly.window.30days")
            }
        }
    }

    @State private var window: WindowOption = .week
    @State private var copiedReport = false

    private var analytics: WeeklyAnalytics {
        WeeklyAnalytics.compute(recordings: model.recordings, days: window.rawValue)
    }

    var body: some View {
        let data = analytics
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    kpiRow(data)
                    dailyChartCard(data)
                    if !data.topCollaborators.isEmpty {
                        collaboratorsSection(data)
                    }
                    weeklyReportCard(data)
                }
                .padding(18)
            }
        }
        .frame(width: 700, height: 600)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "chart.bar.doc.horizontal")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr("weekly.sheet.title"))
                    .font(.headline)
                    .lineLimit(1)
                Text(L10n.tr("weekly.sheet.subtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Picker("", selection: $window) {
                ForEach(WindowOption.allCases) { opt in
                    Text(opt.title).tag(opt)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize()

            Button(L10n.tr("닫기")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func kpiRow(_ data: WeeklyAnalytics) -> some View {
        HStack(spacing: 12) {
            kpiCard(
                icon: "waveform",
                title: L10n.tr("weekly.kpi.meetings"),
                value: L10n.tr("storage.countFormat", data.meetingCount),
                subtitle: L10n.tr("weekly.kpi.avgDuration", formatShortDuration(data.averageDuration)))
            kpiCard(
                icon: "clock",
                title: L10n.tr("weekly.kpi.totalTime"),
                value: formatShortDuration(data.totalDuration),
                subtitle: window.title)
            kpiCard(
                icon: "checklist.checked",
                title: L10n.tr("weekly.kpi.actions"),
                value: L10n.tr("actions.openCount", data.openActionItems),
                subtitle: L10n.tr("weekly.kpi.completedActions", data.completedActionItems))
        }
    }

    private func kpiCard(icon: String, title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func dailyChartCard(_ data: WeeklyAnalytics) -> some View {
        let maxDur = max(60, data.dailyBuckets.map(\.totalDuration).max() ?? 60)
        return VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("weekly.chart.title"))
                .font(.callout.weight(.semibold))
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(data.dailyBuckets) { bucket in
                    let frac = min(1, bucket.totalDuration / maxDur)
                    VStack(spacing: 4) {
                        if bucket.meetingCount > 0 {
                            Text(formatCompactMinutes(bucket.totalDuration))
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        RoundedRectangle(cornerRadius: 4)
                            .fill(
                                bucket.meetingCount > 0
                                    ? Color.accentColor
                                    : Color.secondary.opacity(0.18)
                            )
                            .frame(height: max(6, CGFloat(frac) * 76))
                        Text(bucket.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 110, alignment: .bottom)
        }
        .padding(14)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }

    private func collaboratorsSection(_ data: WeeklyAnalytics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("weekly.collaborators.title"))
                .font(.callout.weight(.semibold))
            HStack(spacing: 8) {
                ForEach(data.topCollaborators) { person in
                    HStack(spacing: 5) {
                        Image(systemName: "person.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                        Text(person.name)
                            .font(.caption.weight(.medium))
                        Text("×\(person.meetingCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.quaternary.opacity(0.45), in: .capsule)
                }
            }
        }
    }

    private func weeklyReportCard(_ data: WeeklyAnalytics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.tr("weekly.report.title"), systemImage: "sparkles")
                    .font(.callout.weight(.semibold))
                Spacer()
                if !intelligence.weeklyReportText.isEmpty && !intelligence.isGeneratingWeeklyReport {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(intelligence.weeklyReportText, forType: .string)
                        copiedReport = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedReport = false
                        }
                    } label: {
                        Label(
                            copiedReport ? L10n.tr("복사됨") : L10n.tr("복사"),
                            systemImage: copiedReport ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if intelligence.isGeneratingWeeklyReport {
                    Button(L10n.tr("중지")) {
                        intelligence.cancelWeeklyReport()
                    }
                    .controlSize(.small)
                } else {
                    Button {
                        Task { await intelligence.generateWeeklyReport(from: data) }
                    } label: {
                        Label(L10n.tr("weekly.report.generate"), systemImage: "wand.and.stars")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(data.recordings.isEmpty || !intelligence.isReady)
                }
            }

            if let error = intelligence.weeklyReportError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if !intelligence.weeklyReportText.isEmpty {
                MarkdownNoteView(text: intelligence.weeklyReportText)
                    .padding(12)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text(
                    intelligence.isReady
                        ? L10n.tr("weekly.report.hint")
                        : L10n.tr("copilot.help.notReady")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }

    private func formatShortDuration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded()))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        if hours > 0 {
            return L10n.tr("weekly.duration.hm", hours, mins)
        }
        return L10n.tr("weekly.duration.m", max(0, mins))
    }

    private func formatCompactMinutes(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int((seconds / 60).rounded()))
        return "\(mins)m"
    }
}
