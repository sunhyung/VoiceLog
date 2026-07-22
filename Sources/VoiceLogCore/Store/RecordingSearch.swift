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
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return recordings }
        return recordings.filter { matches($0, query: needle) }
    }

    /// Whether the title, the imported filename, any speaker name, or any segment text
    /// contains `query`.
    public static func matches(_ recording: Recording, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }

        if contains(recording.title, needle) { return true }
        if let filename = recording.importedFilename, contains(filename, needle) { return true }
        if recording.speakers.contains(where: { contains($0.displayName, needle) }) { return true }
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
