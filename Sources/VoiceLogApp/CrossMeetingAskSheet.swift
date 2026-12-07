import AppKit
import SwiftUI
import VoiceLogCore

/// Cross-meeting AI Q&A sheet (`⇧⌘K`).
///
/// Searches and ranks the user's saved meetings (All / Recent 5 / Pinned / Specific Tag),
/// packs relevant notes and timestamped transcript excerpts into the configured LLM, streams
/// a Markdown answer, and surfaces clickable source-meeting chips to jump straight to any
/// referenced recording.
struct CrossMeetingAskSheet: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    let onSelectRecording: (Recording.ID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var scope: CrossMeetingScope = .all
    @State private var question = ""
    @State private var didCopy = false
    @FocusState private var isInputFocused: Bool

    private var starterSuggestions: [String] {
        [
            L10n.tr("crossMeeting.suggestion.decisions"),
            L10n.tr("crossMeeting.suggestion.actions"),
            L10n.tr("crossMeeting.suggestion.summary"),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            scopeStrip
            if let warning = intelligence.privacyWarning {
                privacyBanner(warning)
            }
            contentArea
            Divider()
            inputBar
        }
        .frame(minWidth: 600, idealWidth: 660, minHeight: 460, idealHeight: 540)
        .onAppear { isInputFocused = true }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.tr("전체 회의에 질문하기"))
                    .font(.headline)
                Text(L10n.tr("crossMeeting.subtitle", model.recordings.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !intelligence.crossMeetingAnswer.isEmpty && !intelligence.isAskingAcrossMeetings {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        intelligence.crossMeetingAnswer, forType: .string)
                    didCopy = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        didCopy = false
                    }
                } label: {
                    Label(
                        didCopy ? L10n.tr("복사됨") : L10n.tr("복사"),
                        systemImage: didCopy ? "checkmark" : "doc.on.doc"
                    )
                }
                .controlSize(.small)

                Button(L10n.tr("초기화")) {
                    intelligence.clearCrossMeetingAsk()
                }
                .controlSize(.small)
            }
            Button(L10n.tr("닫기")) {
                intelligence.cancelCrossMeetingAsk()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Scope Picker

    private var scopeStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text(L10n.tr("대상:"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                scopeChip(L10n.tr("전체 회의"), target: .all)
                scopeChip(L10n.tr("최근 5개"), target: .recent(5))
                if model.hasPinnedRecordings {
                    scopeChip(L10n.tr("고정됨"), target: .pinned)
                }
                ForEach(model.allTags, id: \.self) { tag in
                    scopeChip("#\(tag)", target: .tag(tag))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.quaternary.opacity(0.18))
    }

    private func scopeChip(_ title: String, target: CrossMeetingScope) -> some View {
        let selected = scope == target
        return Button {
            scope = target
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(
                    selected
                        ? AnyShapeStyle(Color.accentColor)
                        : AnyShapeStyle(.quaternary.opacity(0.5)),
                    in: .capsule)
        }
        .buttonStyle(.plain)
        .disabled(intelligence.isAskingAcrossMeetings)
    }

    private func privacyBanner(_ warning: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "network")
                .font(.caption)
                .foregroundStyle(.orange)
            Text(warning)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }

    // MARK: - Content Area

    private var contentArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !intelligence.isReady {
                    notConfiguredNotice
                } else if model.recordings.isEmpty {
                    ContentUnavailableView(
                        L10n.tr("저장된 녹음이 없습니다"),
                        systemImage: "waveform",
                        description: Text(L10n.tr("crossMeeting.emptyLibrary"))
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else if intelligence.crossMeetingQuestion.isEmpty
                    && intelligence.crossMeetingAnswer.isEmpty
                    && !intelligence.isAskingAcrossMeetings
                {
                    starterSection
                } else {
                    answerSection
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notConfiguredNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.tr("AI 제공자가 설정되지 않았습니다"), systemImage: "sparkles")
                .font(.callout.weight(.semibold))
            Text(L10n.tr("crossMeeting.notConfiguredHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
            SettingsLink {
                Text(L10n.tr("AI 설정 열기…"))
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var starterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("추천 질문"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(starterSuggestions, id: \.self) { suggestion in
                Button {
                    question = suggestion
                    submit()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "text.bubble")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                        Text(suggestion)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var answerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !intelligence.crossMeetingQuestion.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "questionmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(intelligence.crossMeetingQuestion)
                        .font(.callout.weight(.semibold))
                        .textSelection(.enabled)
                }
            }

            if let error = intelligence.crossMeetingError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            if intelligence.isAskingAcrossMeetings && intelligence.crossMeetingAnswer.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(
                        L10n.tr(
                            "crossMeeting.analyzing",
                            intelligence.crossMeetingSources.count)
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else if !intelligence.crossMeetingAnswer.isEmpty {
                MarkdownNoteView(text: intelligence.crossMeetingAnswer)
                    .padding(12)
                    .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            }

            if !intelligence.crossMeetingSources.isEmpty {
                sourcesSection
            }
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr("참조한 회의 (%d개)", intelligence.crossMeetingSources.count))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(intelligence.crossMeetingSources) { recording in
                        Button {
                            onSelectRecording(recording.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "waveform")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                Text(recording.title)
                                    .font(.caption)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(.quaternary.opacity(0.45), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("이 회의로 이동"))
                    }
                }
            }
        }
    }

    // MARK: - Input Bar

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField(L10n.tr("여러 회의에 걸쳐 궁금한 내용을 물어보세요…"), text: $question, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .focused($isInputFocused)
                .onSubmit(submit)
                .disabled(!intelligence.isReady || model.recordings.isEmpty)

            if intelligence.isAskingAcrossMeetings {
                Button(L10n.tr("중단")) {
                    intelligence.cancelCrossMeetingAsk()
                }
                .controlSize(.regular)
            } else {
                Button {
                    submit()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("질문 보내기"))
                .disabled(
                    !intelligence.isReady
                        || model.recordings.isEmpty
                        || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
    }

    private func submit() {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !intelligence.isAskingAcrossMeetings, intelligence.isReady else {
            return
        }
        question = ""
        Task {
            await intelligence.askAcrossMeetings(
                question: trimmed,
                recordings: model.recordings,
                scope: scope)
        }
    }
}
