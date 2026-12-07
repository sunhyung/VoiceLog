import Foundation

/// Finds recordings and segments by what was said in them.
///
/// A transcription library is only useful if you can get back to the moment you half-remember,
/// so search covers the transcript text itself — not just titles. Speaker names are searchable
/// too, which is how "what did 김철수 say about the deadline" actually gets answered.
public enum RecordingSearch {

    /// Options that make search behave the way people expect when typing quickly: case is
    /// ignored, and accented Latin text matches its unaccented form. Korean is unaffected by
    /// the diacritic folding but costs nothing.
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// Recordings matching `query`, in their original order.
    ///
    /// An empty or whitespace-only query matches everything, so clearing the field restores
    /// the full library rather than emptying it.
    public static func filter(_ recordings: [Recording], query: String) -> [Recording] {
        filter(recordings, query: query, tag: nil, pinnedOnly: false)
    }

    /// Recordings matching `query`, optional `tag`, and optional `pinnedOnly` flag,
    /// preserving their original order.
    public static func filter(
        _ recordings: [Recording],
        query: String,
        tag: String?,
        pinnedOnly: Bool = false
    ) -> [Recording] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTag = tag.flatMap(Recording.normalizedTag)

        return recordings.filter { recording in
            if pinnedOnly && !recording.pinned { return false }
            if let normalizedTag {
                let hasTag = recording.tagList.contains {
                    $0.localizedCaseInsensitiveCompare(normalizedTag) == .orderedSame
                }
                if !hasTag { return false }
            }
            if !needle.isEmpty && !matches(recording, query: needle) { return false }
            return true
        }
    }

    /// Unique tags across `recordings`, ordered by usage count descending then alphabetically.
    public static func allTags(in recordings: [Recording]) -> [String] {
        var counts: [String: (canonical: String, count: Int)] = [:]
        for recording in recordings {
            for tag in recording.tagList {
                let key = tag.lowercased()
                if var entry = counts[key] {
                    entry.count += 1
                    counts[key] = entry
                } else {
                    counts[key] = (tag, 1)
                }
            }
        }
        return counts.values
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.canonical.localizedCaseInsensitiveCompare(rhs.canonical)
                    == .orderedAscending
            }
            .map(\.canonical)
    }

    /// Whether the title, the imported filename, any tag, any speaker name, or any segment text
    /// contains `query`.
    public static func matches(_ recording: Recording, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }

        if contains(recording.title, needle) { return true }
        if let filename = recording.importedFilename, contains(filename, needle) { return true }
        let tagNeedle = needle.hasPrefix("#") ? String(needle.dropFirst()) : needle
        if !tagNeedle.isEmpty, recording.tagList.contains(where: { contains($0, tagNeedle) }) {
            return true
        }
        if recording.speakers.contains(where: { contains($0.displayName, needle) }) { return true }
        if recording.hasUserMemo, contains(recording.trimmedUserMemo, needle) { return true }
        return recording.segments.contains { contains($0.text, needle) }
    }

    /// Segments whose text contains `query`, for highlighting inside an open transcript.
    ///
    /// Deliberately text-only: a speaker-name match should not light up every line that person
    /// spoke, which would drown the actual hits.
    public static func matchingSegmentIDs(in recording: Recording, query: String) -> Set<UUID> {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        return Set(
            recording.segments
                .filter { contains($0.text, needle) }
                .map(\.id))
    }

    private static func contains(_ haystack: String, _ needle: String) -> Bool {
        haystack.range(of: needle, options: options) != nil
    }
}
