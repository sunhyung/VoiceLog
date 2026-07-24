import AVFoundation
import AppKit
import Observation
import SwiftUI
import VoiceLogCore

struct TranscriptView: View {
    @Bindable var model: RecorderViewModel
    @Bindable var intelligence: IntelligenceViewModel
    let recording: Recording

    @State private var player = TrackPlayer()
    @State private var draftTitle = ""
    /// Remembered across launches: whether the AI pane is wanted is a working preference, not
    /// a property of any one recording.
    @AppStorage("VoiceLog.showAIPanel") private var showsAIPanel = true

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                transcript
            }
            if showsAIPanel {
                Divider()
                IntelligencePanel(
                    model: model, intelligence: intelligence, recording: recording)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsAIPanel.toggle()
                } label: {
                    Label("AI 패널", systemImage: "sparkles")
                }
                .help(showsAIPanel ? "AI 패널 숨기기" : "AI 패널 보기")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    // Formats first, translations as sub-menus. A translated transcript is the
                    // point of translating at all — subtitles in the viewer's language — so it
                    // belongs in the same menu as the original, not behind a separate flow.
                    ForEach(TranscriptFormat.allCases) { format in
                        Button(format.displayName) { export(as: format, translation: nil) }
                    }
                    Divider()
                    Button("PDF") { exportDocument(.pdf, translation: nil) }
                    Button("Word (.docx)") { exportDocument(.docx, translation: nil) }
                    Divider()
                    Button(
                        model.hasObsidianVault ? "Obsidian 볼트로 보내기" : "Obsidian 볼트 지정…"
                    ) {
                        sendToObsidian()
                    }
                    if let translations = recording.translations, !translations.isEmpty {
                        Divider()
                        ForEach(translations) { translation in
                            Menu(translation.displayName) {
                                ForEach(TranscriptFormat.allCases) { format in
                                    Button(format.displayName) {
                                        export(as: format, translation: translation)
                                    }
                                }
                                Divider()
                                Button("PDF") { exportDocument(.pdf, translation: translation) }
                                Button("Word (.docx)") {
                                    exportDocument(.docx, translation: translation)
                                }
                            }
                        }
                    }
                } label: {
                    Label("내보내기", systemImage: "square.and.arrow.up")
                }
                .disabled(recording.segments.isEmpty)
            }
        }
        .onAppear { draftTitle = recording.title }
        .onChange(of: recording.id) {
            draftTitle = recording.title
            player.stop()
        }
        .onDisappear { player.stop() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("제목", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .onSubmit {
                    let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != recording.title else { return }
                    Task { await model.rename(recording, to: trimmed) }
                }

            HStack(spacing: 10) {
                Text(recording.createdAt, format: .dateTime.year().month().day().hour().minute())
                Text("·")
                Text(durationText)
                if player.isPlaying {
                    Text("·")
                    Button("정지") { player.stop() }
                        .buttonStyle(.link)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            if !recording.speakers.isEmpty {
                speakerLegend
            }
        }
        .padding(16)
    }

    /// Speaker names are editable in place. For an in-person recording this is the only way
    /// the transcript can gain a "나" — the diarizer separates the voices in a shared room but
    /// cannot know which one is the person holding the Mac.
    private var speakerLegend: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ForEach(recording.speakers) { speaker in
                    SpeakerNameField(speaker: speaker) { newName in
                        Task {
                            await model.renameSpeaker(
                                withID: speaker.id, in: recording, to: newName)
                        }
                    }
                }
            }
            Text("화자 이름을 눌러 바꿀 수 있습니다. 본인은 ‘나’로 지정하세요.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcript: some View {
        if recording.segments.isEmpty {
            ContentUnavailableView(
                "전사된 내용이 없습니다",
                systemImage: "text.badge.xmark",
                description: Text("녹음은 저장되어 있습니다. 전사가 실패했다면 언어 설정을 확인해 보세요."))
        } else {
            ScrollView {
                let highlighted = model.matchingSegmentIDs(in: recording)
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(recording.segments) { segment in
                        SegmentRow(
                            segment: segment,
                            speaker: recording.speaker(withID: segment.speakerID),
                            fallbackName: recording.displayName(forSpeakerID: segment.speakerID),
                            isSearchHit: highlighted.contains(segment.id),
                            onPlay: { Task { await play(segment) } },
                            onEdit: { newText in
                                Task {
                                    await model.updateSegment(
                                        withID: segment.id, in: recording, to: newText)
                                }
                            })
                    }
                }
                .padding(16)
            }
        }
    }

    private func play(_ segment: TranscriptSegment) async {
        guard let url = await model.trackURL(for: recording, track: segment.track) else { return }
        player.play(url: url, from: segment.range.start)
    }

    private var durationText: String {
        let total = Int(recording.duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d분 %02d초", minutes, secs)
    }

    // MARK: - Export

    /// Files the transcript into the Obsidian vault, asking for one the first time.
    ///
    /// The note is revealed in the Finder afterwards. An integration that writes a file
    /// somewhere and says nothing leaves the user to go hunting for it.
    private func sendToObsidian() {
        if model.obsidianVaultURL == nil {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "볼트 선택"
            panel.message = "전사문을 노트로 저장할 Obsidian 볼트 폴더를 고르세요."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            model.setObsidianVault(url)
        }
        Task {
            if let note = await model.sendToObsidian(recording) {
                NSWorkspace.shared.activateFileViewerSelecting([note])
            }
        }
    }

    private func exportDocument(_ format: DocumentFormat, translation: TranslatedTranscript?) {
        let subject = translation.map { recording.applyingTranslation($0) } ?? recording

        let panel = NSSavePanel()
        var name = TranscriptExporter.suggestedFilename(for: subject, document: format)
        if let translation {
            let stem = (name as NSString).deletingPathExtension
            name = "\(stem).\(translation.languageIdentifier).\(format.fileExtension)"
        }
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Rendering can take a moment on a long meeting, and it does not need the main thread.
        Task.detached {
            let data = format.data(for: subject)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                await MainActor.run { model.errorMessage = error.localizedDescription }
            }
        }
    }

    private func export(as format: TranscriptFormat, translation: TranslatedTranscript?) {
        // The exported recording is the original with its text swapped, so timings and speakers
        // survive; only the words change.
        let subject = translation.map { recording.applyingTranslation($0) } ?? recording

        let panel = NSSavePanel()
        var name = TranscriptExporter.suggestedFilename(for: subject, format: format)
        if let translation {
            // Distinguishes the file on disk, where two exports of one meeting would otherwise
            // be indistinguishable until opened.
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            name = "\(stem).\(translation.languageIdentifier).\(ext)"
        }
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.transcript(for: subject, as: format)
                .write(to: url, atomically: true, encoding: .utf8)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Editable speaker name

private struct SpeakerNameField: View {
    let speaker: Speaker
    let onCommit: (String) -> Void

    @State private var draft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(SpeakerPalette.color(for: speaker.colorIndex))
                .frame(width: 9, height: 9)
            TextField("이름", text: $draft)
                .textFieldStyle(.plain)
                .font(.caption)
                .focused($isFocused)
                .frame(width: 72)
                .onSubmit { commit() }
                // Committing on focus loss too: clicking away is how people expect an inline
                // field to save, and losing the edit silently would be worse than saving it.
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(isFocused ? 0.8 : 0.35), in: .capsule)
        .onAppear { draft = speaker.displayName }
        .onChange(of: speaker.displayName) { _, name in
            // Keep in step when the recording is reloaded after a save elsewhere.
            if !isFocused { draft = name }
        }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            draft = speaker.displayName  // reject a blank name rather than persist it
            return
        }
        guard trimmed != speaker.displayName else { return }
        onCommit(trimmed)
    }
}

// MARK: - Segment row

private struct SegmentRow: View {
    let segment: TranscriptSegment
    let speaker: Speaker?
    let fallbackName: String
    let isSearchHit: Bool
    let onPlay: () -> Void
    let onEdit: (String) -> Void

    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(SpeakerPalette.color(for: speaker?.colorIndex ?? 0))
                    .frame(width: 9, height: 9)
                Text(speaker?.displayName ?? fallbackName)
                    .font(.callout.weight(.semibold))
                Button(timecode) { onPlay() }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("이 지점부터 재생")
            }

            if isEditing {
                // A recogniser is never perfect, so the text is directly correctable. Multi-line
                // because segments are sentences, not words.
                TextEditor(text: $draft)
                    .font(.body)
                    .focused($isFocused)
                    .frame(minHeight: 60)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
                    .onAppear { isFocused = true }
                    .onSubmit(commit)
                HStack(spacing: 8) {
                    Button("저장", action: commit)
                        .keyboardShortcut(.return, modifiers: .command)
                    Button("취소") { isEditing = false }
                        .keyboardShortcut(.escape, modifiers: [])
                }
                .controlSize(.small)
                .font(.caption)
            } else {
                Text(segment.text)
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, isSearchHit ? 4 : 0)
                    .background(
                        isSearchHit ? Color.yellow.opacity(0.28) : .clear,
                        in: .rect(cornerRadius: 4)
                    )
                    .contextMenu {
                        Button("텍스트 수정") { beginEditing() }
                    }
                    .onTapGesture(count: 2) { beginEditing() }
            }
        }
    }

    private func beginEditing() {
        draft = segment.text
        isEditing = true
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isEditing = false
        // A blank edit is treated as a cancel: deleting a segment is a different decision.
        guard !trimmed.isEmpty, trimmed != segment.text else { return }
        onEdit(trimmed)
    }

    private var timecode: String {
        let total = Int(segment.range.start)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}

// MARK: - Playback

/// Plays one track at a time, seeking to a segment's start.
///
/// Only a single track plays at once: the microphone and system files are separate streams,
/// and playing the one a segment actually came from is both simpler and less confusing than
/// mixing them live.
@MainActor
@Observable
final class TrackPlayer {
    private(set) var isPlaying = false
    private var player: AVAudioPlayer?
    private var currentURL: URL?

    func play(url: URL, from offset: TimeInterval) {
        if currentURL != url || player == nil {
            player = try? AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
            currentURL = url
        }
        guard let player else { return }
        player.currentTime = min(max(0, offset), max(0, player.duration - 0.05))
        player.play()
        isPlaying = true
    }

    func stop() {
        player?.stop()
        isPlaying = false
    }
}

// MARK: - Colours

enum SpeakerPalette {
    /// Distinct hues that stay legible in both light and dark mode.
    private static let colors: [Color] = [
        .blue, .orange, .purple, .teal, .pink, .green, .indigo, .brown,
    ]

    static func color(for index: Int) -> Color {
        colors[abs(index) % colors.count]
    }
}
