import Foundation

/// Exports a recording's transcript as a Final Cut Pro XML (FCPXML 1.10) file.
///
/// This produces a standard timeline subtitle track directly importable into Final Cut Pro,
/// DaVinci Resolve, and Premiere Pro (via XML import). Each segment becomes a timed title clip
/// aligned to its exact speech audio range.
public enum FCPXMLExporter {

    public static func export(_ recording: Recording) -> String {
        let speakerMap = Dictionary(
            uniqueKeysWithValues: recording.speakers.map { ($0.id, $0.displayName) })
        let projectTitle = escapeXML(recording.title.isEmpty ? "VoiceLog Transcript" : recording.title)
        let totalDuration = max(1.0, recording.duration)
        let totalDurationRational = rationalTime(totalDuration)

        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<!DOCTYPE fcpxml>")
        lines.append("<fcpxml version=\"1.10\">")
        lines.append("    <resources>")
        lines.append("        <format id=\"r1\" name=\"FFVideoFormat1080p2997\" frameDuration=\"1001/30000s\" width=\"1920\" height=\"1080\"/>")
        lines.append("        <effect id=\"r2\" name=\"Basic Title\" uid=\".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti\"/>")
        lines.append("    </resources>")
        lines.append("    <library>")
        lines.append("        <event name=\"VoiceLog\">")
        lines.append("            <project name=\"\(projectTitle)\">")
        lines.append("                <sequence format=\"r1\" duration=\"\(totalDurationRational)\" tcStart=\"0s\" tcFormat=\"NDF\">")
        lines.append("                    <spine>")

        var styleIndex = 1
        for segment in recording.segments {
            let offsetRational = rationalTime(segment.range.start)
            let durationRational = rationalTime(segment.range.duration, minimumFrames: 3)
            let speaker = speakerMap[segment.speakerID] ?? segment.speakerID
            let textContent = escapeXML("[\(speaker)] \(segment.text.trimmingCharacters(in: .whitespacesAndNewlines))")
            let styleId = "ts\(styleIndex)"
            styleIndex += 1

            lines.append("                        <title name=\"\(escapeXML(segment.text))\" lane=\"1\" offset=\"\(offsetRational)\" duration=\"\(durationRational)\" ref=\"r2\">")
            lines.append("                            <text>")
            lines.append("                                <text-style ref=\"\(styleId)\">\(textContent)</text-style>")
            lines.append("                            </text>")
            lines.append("                            <text-style-def id=\"\(styleId)\">")
            lines.append("                                <text-style font=\"Helvetica\" fontSize=\"42\" fontFace=\"Regular\" fontColor=\"1 1 1 1\" alignment=\"center\"/>")
            lines.append("                            </text-style-def>")
            lines.append("                        </title>")
        }

        lines.append("                    </spine>")
        lines.append("                </sequence>")
        lines.append("            </project>")
        lines.append("        </event>")
        lines.append("    </library>")
        lines.append("</fcpxml>")

        return lines.joined(separator: "\n")
    }

    /// Expresses a time in seconds as a 29.97fps frame-aligned FCPXML rational time string,
    /// e.g. `"45045/30000s"` (45 frames × 1001/30000s), matching `frameDuration="1001/30000s"`.
    public static func rationalTime(_ seconds: TimeInterval, minimumFrames: Int = 0) -> String {
        let frames = max(minimumFrames, Int(round(max(0, seconds) * 30000.0 / 1001.0)))
        if frames == 0 { return "0s" }
        return "\(frames * 1001)/30000s"
    }

    private static func escapeXML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
