import Foundation
import UniformTypeIdentifiers

/// The file formats a transcript can be written out as.
public enum TranscriptFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case markdown
    case plainText
    case srt
    case vtt
    case fcpxml
    case html
    case json
    case csv

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .markdown: return "Markdown"
        case .plainText: return L10n.tr("일반 텍스트")
        case .srt: return L10n.tr("SubRip 자막 (.srt)")
        case .vtt: return L10n.tr("WebVTT 자막 (.vtt)")
        case .fcpxml: return "Final Cut Pro XML (.fcpxml)"
        case .html: return "HTML"
        case .json: return "JSON"
        case .csv: return L10n.tr("CSV (스프레드시트)")
        }
    }

    public var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .plainText: return "txt"
        case .srt: return "srt"
        case .vtt: return "vtt"
        case .fcpxml: return "fcpxml"
        case .html: return "html"
        case .json: return "json"
        case .csv: return "csv"
        }
    }

    public var contentType: UTType {
        switch self {
        case .fcpxml: return .xml
        case .html: return .html
        case .json: return .json
        case .csv: return .commaSeparatedText
        // No system UTType for SubRip or WebVTT; they are plain text on disk.
        case .markdown, .plainText, .srt, .vtt: return .plainText
        }
    }
}

/// Formats whose output is bytes rather than text.
///
/// Kept apart from `TranscriptFormat` rather than folded into it. The text formats all return a
/// `String` and a single API can serve them; PDF and Word return `Data`, and merging the two
/// would force every caller to handle a `Data` it has no use for — or force these two through a
/// string, which cannot hold either of them.
public enum DocumentFormat: String, Codable, Sendable, CaseIterable, Identifiable {
    case pdf
    case docx

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pdf: return "PDF"
        case .docx: return "Word (.docx)"
        }
    }

    public var fileExtension: String { rawValue }

    public var contentType: UTType {
        switch self {
        case .pdf: return .pdf
        // The Word type is not a system constant; identifying it by extension is what the save
        // panel needs, and an unknown identifier would leave the panel with no extension at all.
        case .docx: return UTType(filenameExtension: "docx") ?? .data
        }
    }

    /// The bytes for `recording` in this format.
    public func data(
        for recording: Recording, locale: Locale = .current, timeZone: TimeZone = .current
    ) -> Data {
        switch self {
        case .pdf: return PDFExporter.export(recording, locale: locale, timeZone: timeZone)
        case .docx: return DocxExporter.export(recording, locale: locale, timeZone: timeZone)
        }
    }
}

/// Renders a recording into any supported text format.
///
/// Subtitle formats exist because a transcript is only half of what people want from a
/// recording — the other half is putting the words back on the video they came from. SRT and
/// WebVTT both carry the speaker inline, so attribution survives the trip into a video editor.
public enum TranscriptExporter {

    public static func export(
        _ recording: Recording,
        as format: TranscriptFormat,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        switch format {
        case .markdown:
            return MarkdownExporter.export(recording, locale: locale, timeZone: timeZone)
        case .plainText:
            return plainText(recording)
        case .srt:
            return subRip(recording)
        case .vtt:
            return webVTT(recording)
        case .fcpxml:
            return FCPXMLExporter.export(recording)
        case .html:
            return html(recording, locale: locale, timeZone: timeZone)
        case .json:
            return json(recording)
        case .csv:
            return csv(recording)
        }
    }

    /// A suggested filename, with the extension already applied.
    public static func suggestedFilename(for recording: Recording, format: TranscriptFormat)
        -> String
    {
        // Slashes and colons would be read as path separators by the save panel.
        let safeTitle =
            recording.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = safeTitle.isEmpty ? "transcript" : safeTitle
        return "\(base).\(format.fileExtension)"
    }

    public static func suggestedFilename(for recording: Recording, document: DocumentFormat)
        -> String
    {
        let base = (suggestedFilename(for: recording, format: .plainText) as NSString)
            .deletingPathExtension
        return "\(base).\(document.fileExtension)"
    }

    // MARK: - Formats

    private static func plainText(_ recording: Recording) -> String {
        guard !recording.segments.isEmpty else { return "" }
        return recording.segments
            .map { segment in
                let name = recording.displayName(forSpeakerID: segment.speakerID)
                return "[\(clockTimecode(segment.range.start))] \(name)\n\(segment.text)"
            }
            .joined(separator: "\n\n") + "\n"
    }

    private static func subRip(_ recording: Recording) -> String {
        guard !recording.segments.isEmpty else { return "" }
        return recording.segments.enumerated()
            .map { index, segment in
                let name = recording.displayName(forSpeakerID: segment.speakerID)
                return """
                    \(index + 1)
                    \(subtitleTimecode(segment.range.start, millisecondSeparator: ",")) --> \
                    \(subtitleTimecode(segment.range.end, millisecondSeparator: ","))
                    \(name): \(segment.text)
                    """
            }
            .joined(separator: "\n\n") + "\n"
    }

    private static func webVTT(_ recording: Recording) -> String {
        let cues = recording.segments.map { segment -> String in
            let name = recording.displayName(forSpeakerID: segment.speakerID)
            return """
                \(subtitleTimecode(segment.range.start, millisecondSeparator: ".")) --> \
                \(subtitleTimecode(segment.range.end, millisecondSeparator: "."))
                <v \(name)>\(segment.text)
                """
        }
        return (["WEBVTT"] + cues).joined(separator: "\n\n") + "\n"
    }

    private static func html(_ recording: Recording, locale: Locale, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .short

        let speakerList =
            recording.speakers.isEmpty
            ? ""
            : "<p class=\"speakers\">\(escape(L10n.tr("참석자"))): "
                + recording.speakers.map { escape($0.displayName) }.joined(separator: ", ")
                + "</p>"

        let body =
            recording.segments.isEmpty
            ? "<p class=\"empty\">\(escape(L10n.tr("전사된 내용이 없습니다.")))</p>"
            : recording.segments.map { segment in
                let name = escape(recording.displayName(forSpeakerID: segment.speakerID))
                return """
                    <section>
                      <h2><span class="time">\(clockTimecode(segment.range.start))</span> \(name)</h2>
                      <p>\(escape(segment.text))</p>
                    </section>
                    """
            }.joined(separator: "\n")

        // Self-contained and print-friendly: the whole point is a file that can be mailed on.
        return """
            <!DOCTYPE html>
            <html lang="\(escape(recording.localeIdentifier))">
            <head>
            <meta charset="utf-8">
            <title>\(escape(recording.title))</title>
            <style>
            body { font: 16px/1.7 -apple-system, BlinkMacSystemFont, sans-serif;
                   max-width: 46rem; margin: 3rem auto; padding: 0 1.5rem; color: #1d1d1f; }
            h1 { font-size: 1.6rem; margin-bottom: .25rem; }
            .meta, .speakers { color: #6e6e73; font-size: .9rem; margin: .25rem 0; }
            section { margin: 1.5rem 0; }
            h2 { font-size: 1rem; margin: 0 0 .3rem; }
            .time { font-variant-numeric: tabular-nums; color: #6e6e73; font-weight: 400; }
            p { margin: 0; }
            .empty { color: #6e6e73; font-style: italic; }
            @media (prefers-color-scheme: dark) {
              body { background: #1d1d1f; color: #f5f5f7; }
              .meta, .speakers, .time, .empty { color: #a1a1a6; }
            }
            </style>
            </head>
            <body>
            <h1>\(escape(recording.title))</h1>
            <p class="meta">\(escape(formatter.string(from: recording.createdAt))) · \(clockTimecode(recording.duration))</p>
            \(speakerList)
            \(body)
            </body>
            </html>

            """
    }

    private static func json(_ recording: Recording) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(recording),
            let string = String(data: data, encoding: .utf8)
        else { return "{}" }
        return string + "\n"
    }

    // MARK: - Helpers

    /// `mm:ss`, widening to `h:mm:ss` past an hour. Matches the app's on-screen timecodes.
    /// One row per segment, for a spreadsheet.
    ///
    /// Times are seconds as decimals rather than `mm:ss`, because a spreadsheet can compute
    /// with a number — segment durations, speaking-time totals per person — and cannot with a
    /// timecode string. The readable form is what every other export already offers.
    private static func csv(_ recording: Recording) -> String {
        var rows = ["start,end,speaker,text"]
        for segment in recording.segments {
            let fields = [
                String(format: "%.2f", segment.range.start),
                String(format: "%.2f", segment.range.end),
                recording.displayName(forSpeakerID: segment.speakerID),
                segment.text,
            ]
            rows.append(fields.map(csvField).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    /// Quotes a field per RFC 4180.
    ///
    /// A transcript is the worst case for naive CSV: it routinely contains commas, and a quoted
    /// aside puts double quotes inside a field. Both would shift every later column silently —
    /// the reader sees a well-formed file with the text in the wrong places. Quoting whenever a
    /// separator, quote or newline appears, and doubling embedded quotes, is what prevents that.
    static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
        else { return value }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    static func clockTimecode(_ seconds: TimeInterval) -> String {
        MarkdownExporter.timecode(seconds)
    }

    /// `HH:MM:SS,mmm` for SubRip or `HH:MM:SS.mmm` for WebVTT — both always zero-padded to
    /// hours, which the formats require even for short recordings.
    static func subtitleTimecode(_ seconds: TimeInterval, millisecondSeparator: String) -> String {
        let clamped = max(0, seconds)
        let totalMilliseconds = Int((clamped * 1000).rounded())
        let hours = totalMilliseconds / 3_600_000
        let minutes = (totalMilliseconds % 3_600_000) / 60_000
        let secs = (totalMilliseconds % 60_000) / 1000
        let millis = totalMilliseconds % 1000
        return String(format: "%02d:%02d:%02d", hours, minutes, secs)
            + millisecondSeparator + String(format: "%03d", millis)
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
