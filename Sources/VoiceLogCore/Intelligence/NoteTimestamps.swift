import Foundation

/// Parses and linkifies bracketed meeting timestamps (`[03:12]`, `[1:02:15]`, `[03:12-03:45]`)
/// inside AI-generated notes so clicking a citation jumps straight to that moment in the
/// transcript and audio player.
public enum NoteTimestamps {

    public static let urlScheme = "voicelog-seek"

    /// Parses a timecode like `"03:12"`, `"[3:12]"`, or `"1:02:15"` into seconds.
    ///
    /// For range tokens such as `"[03:12-03:45]"` or `"[03:12–03:45]"`, returns the start time.
    public static func parse(_ raw: String) -> TimeInterval? {
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.hasPrefix("[") && token.hasSuffix("]") {
            token = String(token.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        // Range citation: take the start timestamp before '-', '–', '—', or '~'.
        for separator in ["–", "—", "-", "~"] {
            if let range = token.range(of: separator) {
                token = String(token[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
        else { return nil }

        let nums = parts.compactMap { Int($0) }
        guard nums.count == parts.count else { return nil }

        if nums.count == 2 {
            let minutes = nums[0]
            let seconds = nums[1]
            guard minutes >= 0, (0..<60).contains(seconds) else { return nil }
            return TimeInterval(minutes * 60 + seconds)
        } else {
            let hours = nums[0]
            let minutes = nums[1]
            let seconds = nums[2]
            guard hours >= 0, (0..<60).contains(minutes), (0..<60).contains(seconds) else {
                return nil
            }
            return TimeInterval(hours * 3600 + minutes * 60 + seconds)
        }
    }

    /// Builds a `voicelog-seek://<seconds>` URL for a timestamp.
    public static func url(for seconds: TimeInterval) -> URL? {
        let clamped = Int(max(0, seconds).rounded())
        return URL(string: "\(urlScheme)://\(clamped)")
    }

    /// Extracts the target timestamp in seconds from a `voicelog-seek://` URL.
    public static func seconds(from url: URL) -> TimeInterval? {
        guard url.scheme?.lowercased() == urlScheme else { return nil }
        let raw = (url.host ?? "") + url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !raw.isEmpty, let value = Double(raw), value.isFinite, value >= 0 else { return nil }
        return value
    }

    /// Rewrites bracketed timestamps (e.g. `[03:12]`, `[1:02:15]`, `[03:12-03:45]`) into
    /// clickable inline Markdown links pointing to `voicelog-seek://<seconds>`.
    ///
    /// Existing Markdown links (`[03:12](...)`) and already-escaped brackets are left untouched.
    public static func linkify(_ markdown: String) -> String {
        // Match `[h:mm:ss]` or `[mm:ss]`, optionally followed by a range end `-mm:ss` / `–h:mm:ss`.
        let pattern = #"\[(\d{1,2}:\d{2}(?::\d{2})?(?:\s*[-–—~]\s*\d{1,2}:\d{2}(?::\d{2})?)?)\](?!\()"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return markdown }

        let ns = markdown as NSString
        let matches = regex.matches(in: markdown, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return markdown }

        var result = markdown
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                let fullRange = Range(match.range, in: result),
                let innerRange = Range(match.range(at: 1), in: result)
            else { continue }

            // Skip if immediately preceded by an escaping backslash.
            if fullRange.lowerBound > result.startIndex {
                let prev = result[result.index(before: fullRange.lowerBound)]
                if prev == "\\" { continue }
            }

            let label = String(result[innerRange])
            guard let seconds = parse(label), let linkURL = url(for: seconds) else { continue }
            let replacement = "[\\[\(label)\\]](\(linkURL.absoluteString))"
            result.replaceSubrange(fullRange, with: replacement)
        }
        return result
    }

    /// Finds the segment that best corresponds to `timestamp`: first one containing it,
    /// otherwise the nearest segment by time distance.
    public static func targetSegment(
        in recording: Recording,
        at timestamp: TimeInterval
    ) -> TranscriptSegment? {
        guard !recording.segments.isEmpty else { return nil }
        if let containing = recording.segments.first(where: {
            $0.range.start <= timestamp && timestamp <= $0.range.end
        }) {
            return containing
        }
        return recording.segments.min { a, b in
            distance(from: timestamp, to: a.range) < distance(from: timestamp, to: b.range)
        }
    }

    private static func distance(from time: TimeInterval, to range: TimeRange) -> TimeInterval {
        if time < range.start { return range.start - time }
        if time > range.end { return time - range.end }
        return 0
    }
}
