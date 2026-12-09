import AppKit
import Observation
import SwiftUI
import VoiceLogCore

/// Drives on-demand GitHub Release update checks from the application menu and Settings.
@MainActor
@Observable
final class UpdateController {

    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: SemanticVersion, latest: SemanticVersion)
        case available(current: SemanticVersion, release: ReleaseInfo)
        case failed(String)
    }

    var state: State = .idle
    var isPresentingSheet = false

    var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    func checkForUpdates() {
        isPresentingSheet = true
        state = .checking
        let version = currentVersionString
        Task {
            do {
                let result = try await UpdateChecker.check(currentVersion: version)
                switch result {
                case .upToDate(let current, let latest):
                    state = .upToDate(current: current, latest: latest)
                case .updateAvailable(let current, let release):
                    state = .available(current: current, release: release)
                }
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }
}

struct UpdateCheckSheet: View {
    @Bindable var updater: UpdateController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.title2)
                    .foregroundStyle(iconColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.headline)
                    Text(L10n.tr("현재 버전: v%@", updater.currentVersionString))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            content

            HStack {
                Spacer()
                footerButtons
            }
        }
        .padding(20)
        .frame(width: sheetWidth)
    }

    private var sheetWidth: CGFloat {
        if case .available = updater.state { return 520 }
        return 420
    }

    private var iconName: String {
        switch updater.state {
        case .idle, .checking: return "arrow.triangle.2.circlepath"
        case .upToDate: return "checkmark.circle.fill"
        case .available: return "arrow.down.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch updater.state {
        case .idle, .checking: return .secondary
        case .upToDate: return .green
        case .available: return .accentColor
        case .failed: return .orange
        }
    }

    private var titleText: String {
        switch updater.state {
        case .idle, .checking:
            return L10n.tr("업데이트 확인 중…")
        case .upToDate:
            return L10n.tr("최신 버전을 사용 중입니다")
        case .available(_, let release):
            return L10n.tr("새 버전 %@ 사용 가능", release.tagName)
        case .failed:
            return L10n.tr("업데이트 확인 실패")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch updater.state {
        case .idle, .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("GitHub에서 최신 릴리즈를 확인하고 있습니다…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)

        case .upToDate(_, let latest):
            Text(L10n.tr("VoiceLog v%@은(는) 최신 버전입니다.", latest.description))
                .font(.callout)
                .foregroundStyle(.secondary)

        case .available(_, let release):
            if !release.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView {
                    MarkdownNoteView(text: release.body)
                        .padding(14)
                }
                .frame(maxHeight: 300)
                .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                )
            }

        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        switch updater.state {
        case .idle, .checking:
            Button(L10n.tr("닫기")) { dismiss() }
                .keyboardShortcut(.cancelAction)

        case .upToDate:
            Button(L10n.tr("확인")) { dismiss() }
                .keyboardShortcut(.defaultAction)

        case .available(_, let release):
            Button(L10n.tr("나중에")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L10n.tr("릴리즈 페이지 열기")) {
                NSWorkspace.shared.open(release.htmlURL)
                dismiss()
            }
            if let dmgURL = release.dmgDownloadURL {
                Button(L10n.tr("DMG 다운로드")) {
                    NSWorkspace.shared.open(dmgURL)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }

        case .failed:
            Button(L10n.tr("닫기")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(L10n.tr("재시도")) {
                updater.checkForUpdates()
            }
            .keyboardShortcut(.defaultAction)
        }
    }
}
