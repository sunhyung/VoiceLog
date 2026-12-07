import AVFoundation
import AppKit
import SwiftUI
import VoiceLogCore

/// Sheet browsing Apple's Voice Memos library (including iCloud-synced iPhone recordings)
/// with search, inline audio preview, duplicate badges, and multi-select 1-click import.
struct VoiceMemosSheet: View {
    @Bindable var model: RecorderViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var scanResult: VoiceMemosScanResult = .loaded([])
    @State private var isLoading = true
    @State private var searchQuery = ""
    @State private var hidesImported = false
    @State private var selectedFilenames: Set<String> = []
    @State private var previewingFilename: String?
    @State private var previewPlayer: AVAudioPlayer?

    private var importedFilenames: Set<String> {
        Set(model.recordings.compactMap(\.importedFilename))
    }

    private var allItems: [VoiceMemoItem] {
        if case .loaded(let items) = scanResult { return items }
        return []
    }

    private var visibleItems: [VoiceMemoItem] {
        let needle = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return allItems.filter { item in
            if hidesImported && importedFilenames.contains(item.filename) { return false }
            if !needle.isEmpty {
                return item.title.localizedCaseInsensitiveContains(needle)
                    || item.filename.localizedCaseInsensitiveContains(needle)
            }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 440, idealHeight: 520)
        .onAppear { reload() }
        .onDisappear { stopPreview() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "waveform.circle.fill")
                .font(.title2)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.tr("Apple 음성 메모에서 가져오기"))
                    .font(.headline)
                Text(L10n.tr("voiceMemos.subtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                reload()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("새로고침"))
            .accessibilityLabel(L10n.tr("새로고침"))
            .disabled(isLoading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading {
            VStack(spacing: 8) {
                ProgressView()
                Text(L10n.tr("음성 메모 목록을 불러오는 중…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch scanResult {
            case .permissionRequired(let folderURL):
                permissionCard(for: folderURL)
            case .notFound:
                ContentUnavailableView(
                    L10n.tr("음성 메모 폴더를 찾을 수 없습니다"),
                    systemImage: "waveform.slash",
                    description: Text(L10n.tr("voiceMemos.notFound.hint"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded:
                loadedListView
            }
        }
    }

    private func permissionCard(for folderURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            VStack(alignment: .leading, spacing: 10) {
                Label(
                    L10n.tr("Apple 음성 메모 접근 권한이 필요합니다"),
                    systemImage: "lock.shield"
                )
                .font(.headline)

                Text(L10n.tr("voiceMemos.permission.body"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(folderURL.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    Button(L10n.tr("음성 메모 폴더 선택…")) {
                        chooseVoiceMemosFolder(startingAt: folderURL)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(L10n.tr("전체 디스크 접근 권한 열기")) {
                        if let url = URL(
                            string:
                                "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
                        ) {
                            NSWorkspace.shared.open(url)
                        }
                    }

                    Button(L10n.tr("다시 확인")) {
                        reload()
                    }
                }
            }
            .padding(18)
            .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loadedListView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    TextField(L10n.tr("음성 메모 검색"), text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))

                Toggle(L10n.tr("미가져온 항목만"), isOn: $hidesImported)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Button(
                    allVisibleSelected ? L10n.tr("선택 해제") : L10n.tr("전체 선택")
                ) {
                    if allVisibleSelected {
                        for item in visibleItems { selectedFilenames.remove(item.filename) }
                    } else {
                        for item in visibleItems { selectedFilenames.insert(item.filename) }
                    }
                }
                .controlSize(.small)
                .disabled(visibleItems.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if visibleItems.isEmpty {
                ContentUnavailableView(
                    L10n.tr("표시할 음성 메모가 없습니다"),
                    systemImage: "waveform",
                    description: Text(
                        allItems.isEmpty
                            ? L10n.tr("voiceMemos.empty.library")
                            : L10n.tr("voiceMemos.empty.filtered"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(visibleItems) { item in
                        memoRow(item)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func memoRow(_ item: VoiceMemoItem) -> some View {
        let isSelected = selectedFilenames.contains(item.filename)
        let isImported = importedFilenames.contains(item.filename)
        let isPreviewing = previewingFilename == item.filename

        return HStack(spacing: 10) {
            Button {
                if isSelected {
                    selectedFilenames.remove(item.filename)
                } else {
                    selectedFilenames.insert(item.filename)
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if isImported {
                        Text(L10n.tr("이미 가져옴"))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .foregroundStyle(.green)
                            .background(Color.green.opacity(0.14), in: .capsule)
                    }
                }
                HStack(spacing: 6) {
                    Text(item.createdAt, format: .dateTime.year().month().day().hour().minute())
                    Text("·")
                    Text(formatDuration(item.duration))
                        .monospacedDigit()
                    Text("·")
                    Text(
                        ByteCountFormatter.string(
                            fromByteCount: item.fileSize, countStyle: .file))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelected {
                    selectedFilenames.remove(item.filename)
                } else {
                    selectedFilenames.insert(item.filename)
                }
            }

            Spacer(minLength: 4)

            Button {
                togglePreview(for: item)
            } label: {
                Image(systemName: isPreviewing ? "stop.circle.fill" : "play.circle")
                    .font(.title3)
                    .foregroundStyle(isPreviewing ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(isPreviewing ? L10n.tr("미리듣기 중지") : L10n.tr("미리듣기"))
            .accessibilityLabel(isPreviewing ? L10n.tr("미리듣기 중지") : L10n.tr("미리듣기"))
        }
        .padding(.vertical, 3)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Text(L10n.tr("%d개 선택", selectedFilenames.count))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.tr("취소")) {
                stopPreview()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(L10n.tr("가져와서 전사하기")) {
                let chosen = allItems.filter { selectedFilenames.contains($0.filename) }
                guard !chosen.isEmpty else { return }
                stopPreview()
                dismiss()
                Task { await model.importVoiceMemos(chosen) }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(selectedFilenames.isEmpty || model.phase.isBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Helpers

    private var allVisibleSelected: Bool {
        !visibleItems.isEmpty
            && visibleItems.allSatisfy { selectedFilenames.contains($0.filename) }
    }

    private func reload() {
        stopPreview()
        isLoading = true
        let customDir = model.voiceMemosFolderURL
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                VoiceMemosLibrary.scan(directory: customDir)
            }.value
            scanResult = result
            isLoading = false
        }
    }

    private func chooseVoiceMemosFolder(startingAt defaultURL: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = defaultURL
        panel.prompt = L10n.tr("폴더 선택")
        panel.message = L10n.tr("voiceMemos.panel.message")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.setVoiceMemosFolder(url)
        reload()
    }

    private func togglePreview(for item: VoiceMemoItem) {
        if previewingFilename == item.filename {
            stopPreview()
            return
        }
        stopPreview()
        do {
            let player = try AVAudioPlayer(contentsOf: item.url)
            player.play()
            previewPlayer = player
            previewingFilename = item.filename
        } catch {
            stopPreview()
        }
    }

    private func stopPreview() {
        previewPlayer?.stop()
        previewPlayer = nil
        previewingFilename = nil
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : L10n.tr("%d분 %02d초", minutes, secs)
    }
}
