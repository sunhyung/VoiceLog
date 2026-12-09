import SwiftUI
import VoiceLogCore

/// Unified Action Items (To-Do) dashboard across all recorded meetings (`⇧⌘T`), with one-click
/// export to Apple Reminders.
struct ActionItemsSheet: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    @Bindable var reminders: RemindersService
    let onSelectRecording: (Recording.ID) -> Void

    @Environment(\.dismiss) private var dismiss

    enum Filter: String, CaseIterable, Identifiable {
        case open
        case all
        case completed

        var id: String { rawValue }
        var title: String {
            switch self {
            case .open: return L10n.tr("actions.filter.open")
            case .all: return L10n.tr("actions.filter.all")
            case .completed: return L10n.tr("actions.filter.completed")
            }
        }
    }

    struct Entry: Identifiable {
        let recording: Recording
        let item: ActionItem
        var id: UUID { item.id }
    }

    @State private var filter: Filter = .open
    @State private var searchQuery = ""
    @State private var selectedOwner: String? = nil
    @State private var newItemText = ""
    @State private var newItemOwner = ""
    @State private var targetRecordingID: Recording.ID?
    @State private var statusBanner: String?
    @State private var isExtractingAI = false

    private var allEntries: [Entry] {
        model.recordings.flatMap { rec in
            rec.actionItemList.map { Entry(recording: rec, item: $0) }
        }
    }

    private var allOwners: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in allEntries {
            guard let owner = entry.item.owner?.trimmingCharacters(in: .whitespacesAndNewlines),
                !owner.isEmpty
            else { continue }
            let key = owner.lowercased()
            if seen.insert(key).inserted {
                result.append(owner)
            }
        }
        return result.sorted()
    }

    private var filteredEntries: [Entry] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return allEntries.filter { entry in
            switch filter {
            case .open:
                if entry.item.isCompleted { return false }
            case .completed:
                if !entry.item.isCompleted { return false }
            case .all:
                break
            }
            if let owner = selectedOwner {
                if entry.item.owner?.localizedCaseInsensitiveCompare(owner) != .orderedSame {
                    return false
                }
            }
            if !query.isEmpty {
                let matchesText = entry.item.text.localizedCaseInsensitiveContains(query)
                let matchesOwner =
                    entry.item.owner?.localizedCaseInsensitiveContains(query) ?? false
                let matchesMeeting = entry.recording.title.localizedCaseInsensitiveContains(query)
                return matchesText || matchesOwner || matchesMeeting
            }
            return true
        }
    }

    private var openCount: Int {
        allEntries.filter { !$0.item.isCompleted }.count
    }

    private var targetRecording: Recording? {
        if let id = targetRecordingID,
            let match = model.recordings.first(where: { $0.id == id })
        {
            return match
        }
        return model.selectedRecording ?? model.recordings.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            toolbarRow
            if !allOwners.isEmpty {
                ownerChipsRow
            }
            if let notice = statusBanner {
                infoBanner(text: notice, isError: false)
            }
            if let reminderError = reminders.lastError {
                reminderErrorBanner(reminderError)
            }
            Divider()
            contentList
            Divider()
            quickAddBar
        }
        .frame(width: 720, height: 580)
        .onAppear {
            targetRecordingID = model.selectedRecordingID ?? model.recordings.first?.id
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "checklist.checked")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L10n.tr("actions.sheet.title"))
                        .font(.headline)
                    if openCount > 0 {
                        Text(L10n.tr("actions.openCount", openCount))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.14), in: .capsule)
                    }
                }
                Text(L10n.tr("actions.sheet.subtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L10n.tr("닫기")) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Filter & Extraction Toolbar

    private var toolbarRow: some View {
        HStack(spacing: 10) {
            Picker("", selection: $filter) {
                ForEach(Filter.allCases) { f in
                    Text(f.title).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize()

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.tr("actions.search.placeholder"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))

            Button {
                Task {
                    let added = await model.harvestActionItemsFromAllNotes()
                    showStatus(
                        added > 0
                            ? L10n.tr("actions.harvest.added", added)
                            : L10n.tr("actions.harvest.none"))
                }
            } label: {
                Label(L10n.tr("actions.harvest.button"), systemImage: "doc.text.magnifyingglass")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.recordings.isEmpty)
            .help(L10n.tr("actions.harvest.help"))

            if let selected = model.selectedRecording, !selected.segments.isEmpty {
                Button {
                    Task {
                        isExtractingAI = true
                        defer { isExtractingAI = false }
                        if let items = await intelligence.extractActionItems(for: selected) {
                            let added = await model.mergeActionItems(items, into: selected)
                            showStatus(
                                added > 0
                                    ? L10n.tr("actions.extractAI.added", added)
                                    : L10n.tr("actions.harvest.none"))
                        } else if let err = intelligence.errorMessage {
                            showStatus(err)
                        }
                    }
                } label: {
                    if isExtractingAI {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label(L10n.tr("actions.extractAI.button"), systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isExtractingAI || intelligence.isRunning || !intelligence.isReady)
                .help(L10n.tr("actions.extractAI.help", selected.title))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var ownerChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ownerChip(label: L10n.tr("actions.owner.all"), isSelected: selectedOwner == nil) {
                    selectedOwner = nil
                }
                ForEach(allOwners, id: \.self) { owner in
                    ownerChip(
                        label: owner,
                        isSelected: selectedOwner?.localizedCaseInsensitiveCompare(owner)
                            == .orderedSame
                    ) {
                        selectedOwner = selectedOwner == owner ? nil : owner
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private func ownerChip(label: String, isSelected: Bool, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "person.fill")
                    .font(.system(size: 9))
                Text(label)
                    .font(.caption)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                in: .capsule
            )
            .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func infoBanner(text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                statusBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background((isError ? Color.orange : Color.green).opacity(0.1))
    }

    private func reminderErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if reminders.accessState == .denied {
                Button(L10n.tr("시스템 설정 열기")) {
                    reminders.openRemindersPrivacySettings()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
            Button {
                reminders.lastError = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.1))
    }

    // MARK: - List

    @ViewBuilder
    private var contentList: some View {
        if filteredEntries.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "checklist")
                    .font(.system(size: 32))
                    .foregroundStyle(.tertiary)
                Text(
                    allEntries.isEmpty
                        ? L10n.tr("actions.empty.title")
                        : L10n.tr("actions.empty.filtered")
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                if allEntries.isEmpty {
                    Text(L10n.tr("actions.empty.hint"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filteredEntries) { entry in
                        actionRow(entry)
                    }
                }
                .padding(14)
            }
        }
    }

    private func actionRow(_ entry: Entry) -> some View {
        let item = entry.item
        let rec = entry.recording
        return HStack(alignment: .top, spacing: 10) {
            Button {
                Task { await model.toggleActionItem(withID: item.id, in: rec) }
            } label: {
                Image(systemName: item.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(item.isCompleted ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                Text(item.text)
                    .font(.callout)
                    .strikethrough(item.isCompleted)
                    .foregroundStyle(item.isCompleted ? .secondary : .primary)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    if let owner = item.owner, !owner.isEmpty {
                        Label(owner, systemImage: "person.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary.opacity(0.65), in: .capsule)
                    }
                    if let due = item.dueDateText, !due.isEmpty {
                        Label(due, systemImage: "calendar")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: .capsule)
                    }
                    Button {
                        onSelectRecording(rec.id)
                        dismiss()
                    } label: {
                        Label(rec.title, systemImage: "waveform")
                            .font(.caption2)
                            .lineLimit(1)
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.1), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("actions.openMeeting"))
                }
            }

            Spacer(minLength: 8)

            // 1-click Apple Reminders export
            if item.sentToReminders == true {
                Label(L10n.tr("actions.reminders.sent"), systemImage: "checkmark")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.12), in: .capsule)
            } else {
                Button {
                    Task {
                        let ok = await reminders.sendToReminders(
                            item: item,
                            meetingTitle: rec.title,
                            meetingDate: rec.createdAt)
                        if ok {
                            await model.markActionItemSentToReminders(withID: item.id, in: rec)
                            showStatus(L10n.tr("actions.reminders.addedToast"))
                        }
                    }
                } label: {
                    Label(L10n.tr("actions.reminders.send"), systemImage: "list.bullet.circle")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L10n.tr("actions.reminders.help"))
            }

            Button {
                Task { await model.deleteActionItem(withID: item.id, from: rec) }
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("삭제"))
            .padding(.top, 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Quick Manual Add Bar

    private var quickAddBar: some View {
        HStack(spacing: 8) {
            TextField(L10n.tr("actions.add.placeholder"), text: $newItemText)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submitNewItem)

            TextField(L10n.tr("actions.add.ownerPlaceholder"), text: $newItemOwner)
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
                .onSubmit(submitNewItem)

            if !model.recordings.isEmpty {
                Picker("", selection: $targetRecordingID) {
                    ForEach(model.recordings.prefix(20)) { rec in
                        Text(rec.title).tag(Optional(rec.id))
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }

            Button(L10n.tr("추가"), action: submitNewItem)
                .buttonStyle(.borderedProminent)
                .disabled(
                    newItemText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || targetRecording == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func submitNewItem() {
        let text = newItemText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let target = targetRecording else { return }
        let owner = newItemOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        newItemText = ""
        newItemOwner = ""
        Task {
            await model.addActionItem(
                text: text,
                owner: owner.isEmpty ? nil : owner,
                dueDateText: nil,
                to: target)
        }
    }

    private func showStatus(_ message: String) {
        statusBanner = message
        Task {
            try? await Task.sleep(for: .seconds(4))
            if statusBanner == message {
                statusBanner = nil
            }
        }
    }
}
