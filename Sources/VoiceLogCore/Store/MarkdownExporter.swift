import Foundation

/// Renders a recording as Markdown for pasting into notes, tickets, or a wiki.
///
/// Speaker names and timecodes lead each block so the text stays useful after it leaves the
/// app — someone reading the exported file can still tell who said what and jump back to the
/// right moment in the audio.
public enum MarkdownExporter {

    public static func export(
        _ recording: Recording,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var lines: [String] = []

        lines.append("# \(recording.title)")
        lines.append("")
        lines.append(
            "- **\(L10n.tr("일시"))**: \(formattedDate(recording.createdAt, locale: locale, timeZone: timeZone))")
        lines.append("- **\(L10n.tr("길이"))**: \(timecode(recording.duration))")

        if !recording.speakers.isEmpty {
            let names = recording.speakers.map(\.displayName).joined(separator: ", ")
            lines.append("- **\(L10n.tr("참석자"))**: \(names)")
        }

        lines.append("")
        lines.append("---")
        lines.append("")

        if recording.segments.isEmpty {
            lines.append("_\(L10n.tr("전사된 내용이 없습니다."))_")
        } else {
            for segment in recording.segments {
                let name = recording.displayName(forSpeakerID: segment.speakerID)
                lines.append("**[\(timecode(segment.range.start))] \(name)**")
                lines.append("")
                lines.append(segment.text)
                lines.append("")
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// `mm:ss`, widening to `h:mm:ss` only once the recording passes an hour.
    static func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }

    private static func formattedDate(
        _ date: Date, locale: Locale, timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .long
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
