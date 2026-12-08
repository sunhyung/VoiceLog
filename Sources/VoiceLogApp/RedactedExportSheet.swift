import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceLogCore

/// Non-destructive PII redaction & anonymization exporter sheet.
struct RedactedExportSheet: View {
    let recording: Recording
    let onCopied: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var options = RedactionOptions()
    @State private var customTermsText = ""

    private var effectiveOptions: RedactionOptions {
        var opt = options
        opt.customTerms = customTermsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return opt
    }

    private var redactedResult: (recording: Recording, redactionCount: Int) {
        PIIRedactor.redact(recording: recording, options: effectiveOptions)
    }

    private var previewMarkdown: String {
        TranscriptExporter.export(redactedResult.recording, as: .markdown)
    }

    var body: some View {
        let result = redactedResult
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "eye.slash.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("redact.sheet.title"))
                        .font(.headline)
                    Text(L10n.tr("redact.sheet.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(L10n.tr("redact.matchCount", result.redactionCount))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(result.redactionCount > 0 ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: .capsule)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Toggle(L10n.tr("redact.option.phones"), isOn: $options.redactPhones)
                    Toggle(L10n.tr("redact.option.emails"), isOn: $options.redactEmails)
                }
                GridRow {
                    Toggle(L10n.tr("redact.option.cardsIDs"), isOn: $options.redactCardsAndIDs)
                    Toggle(L10n.tr("redact.option.apiKeys"), isOn: $options.redactAPIKeys)
                }
            }
            .font(.callout)

            Toggle(L10n.tr("redact.option.anonymizeSpeakers"), isOn: $options.anonymizeSpeakers)
                .font(.callout)

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("redact.customTerms.label"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L10n.tr("redact.customTerms.placeholder"), text: $customTermsText)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("redact.preview.label"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(String(previewMarkdown.prefix(3_000)))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 190)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Button(L10n.tr("닫기")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("redact.saveMarkdown")) {
                    saveRedactedMarkdown()
                }
                Button(L10n.tr("redact.copyMarkdown")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(previewMarkdown, forType: .string)
                    onCopied()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 580)
    }

    private func saveRedactedMarkdown() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(recording.title)-redacted.md"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? previewMarkdown.write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        dismiss()
    }
}
