import Foundation

/// A transcript rendered into another language, segment by segment.
///
/// Keyed by segment identifier rather than stored as a parallel array: a translation that
/// drifted out of step with the transcript would put the wrong words on the wrong speaker at
/// the wrong time, and an array has no way to notice. Segments that failed to translate are
/// simply absent, so a partial translation is still usable and visibly partial.
public struct TranslatedTranscript: Codable, Hashable, Sendable, Identifiable {
    /// BCP-47 identifier of the target language, e.g. `"en"`.
    public var languageIdentifier: String
    /// Keyed by `TranscriptSegment.id.uuidString`.
    ///
    /// String keys rather than `UUID` keys because Swift encodes a dictionary with non-string
    /// keys as a flat array of alternating keys and values — unreadable in the stored file, and
    /// impossible to inspect or repair by hand.
    public var texts: [String: String]
    public var model: String
    public var createdAt: Date

    public var id: String { languageIdentifier }

    public init(
        languageIdentifier: String,
        texts: [String: String],
        model: String,
        createdAt: Date = Date()
    ) {
        self.languageIdentifier = languageIdentifier
        self.texts = texts
        self.model = model
        self.createdAt = createdAt
    }

    public var displayName: String {
        Locale.current.localizedString(forIdentifier: languageIdentifier) ?? languageIdentifier
    }

    /// The translated text for `segment`, or its original when that segment has none.
    public func text(for segment: TranscriptSegment) -> String {
        texts[segment.id.uuidString] ?? segment.text
    }

    public func hasText(for segment: TranscriptSegment) -> Bool {
        texts[segment.id.uuidString] != nil
    }

    /// How much of `segments` this translation actually covers, 0...1.
    ///
    /// Surfaced rather than hidden: a translation that quietly covers 60% of a meeting looks
    /// complete in a subtitle file, and the missing lines appear as untranslated originals with
    /// no explanation.
    public func coverage(of segments: [TranscriptSegment]) -> Double {
        guard !segments.isEmpty else { return 0 }
        return Double(segments.filter(hasText).count) / Double(segments.count)
    }
}

/// Turns a transcript into another language without disturbing its timing.
///
/// Segment-by-segment rather than whole-transcript: a model handed a wall of text will happily
/// merge two short lines or split a long one, and the result no longer lines up with the audio.
/// Subtitles built from that are worse than none. Numbering each line and matching the reply
/// back by number keeps every segment attached to its own timecode and speaker.
public enum TranscriptTranslator {

    /// How much source text to send in one request.
    ///
    /// Smaller than the summarisation budget on purpose. Translation output is roughly as long
    /// as its input, so a batch has to leave room for both — and a mis-parsed reply costs only
    /// the batch it was in.
    public static let defaultBatchLimit = 4_000

    // MARK: - Batching

    /// Splits `segments` into groups whose combined text stays under `limit` characters.
    ///
    /// Never splits a segment. One longer than the whole budget goes out alone, because half a
    /// sentence cannot be translated into half a sentence.
    public static func batches(
        _ segments: [TranscriptSegment], limit: Int = defaultBatchLimit
    ) -> [[TranscriptSegment]] {
        guard !segments.isEmpty else { return [] }
        let limit = max(1, limit)

        var batches: [[TranscriptSegment]] = []
        var current: [TranscriptSegment] = []
        var length = 0

        for segment in segments {
            let cost = segment.text.count + 1
            if !current.isEmpty, length + cost > limit {
                batches.append(current)
                current = []
                length = 0
            }
            current.append(segment)
            length += cost
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    // MARK: - Prompt

    public static func systemPrompt(targetLanguage: String) -> String {
        let name = Locale.current.localizedString(forIdentifier: targetLanguage) ?? targetLanguage
        return """
            당신은 회의 전사 번역기입니다. 아래 규칙을 반드시 지키세요.
            - 각 줄을 \(name)(으)로 번역합니다.
            - 입력한 줄 번호를 그대로 유지하고, 줄 수를 늘리거나 줄이지 마세요.
            - 한 줄을 두 줄로 나누거나 두 줄을 합치지 마세요. 자막 타이밍이 깨집니다.
            - 번역문만 출력하세요. 설명, 머리말, 코드 블록 표시를 붙이지 마세요.
            - 고유명사, 제품명, 숫자, 날짜는 그대로 두거나 통용되는 표기를 쓰세요.
            - 원문이 이미 \(name)이면 그대로 두세요.
            """
    }

    /// One numbered line per segment.
    ///
    /// Newlines inside a segment are flattened to spaces: the reply is parsed by line, so a
    /// source line spanning two lines would be indistinguishable from two segments.
    public static func userPrompt(for batch: [TranscriptSegment]) -> String {
        batch.enumerated()
            .map { index, segment in
                let flattened = segment.text
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
                return "\(index + 1). \(flattened)"
            }
            .joined(separator: "\n")
    }

    // MARK: - Parsing

    /// Maps a numbered reply back onto the batch it was produced from.
    ///
    /// Deliberately conservative. A line the model did not number, or numbered outside the
    /// batch, is dropped rather than guessed at — silently shifting translations by one would
    /// attribute every remaining line to the wrong speaker at the wrong moment, and nothing
    /// downstream could detect it. Segments with no match keep their original text.
    public static func parse(_ reply: String, for batch: [TranscriptSegment]) -> [String: String] {
        var byNumber: [Int: String] = [:]
        var lastNumber: Int?

        for rawLine in reply.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            // Fenced output is common even when the prompt forbids it.
            if line.hasPrefix("```") { continue }

            if let (number, text) = numberedLine(line) {
                byNumber[number] = text
                lastNumber = number
            } else if !line.isEmpty, let number = lastNumber, byNumber[number] != nil {
                // A translation that wrapped onto another line belongs to the line above it.
                byNumber[number]? += " " + line
            }
        }

        var result: [String: String] = [:]
        for (index, segment) in batch.enumerated() {
            guard let text = byNumber[index + 1] else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            result[segment.id.uuidString] = trimmed
        }
        return result
    }

    /// Splits `1. text`, `1) text` or `1: text` into its number and its text.
    private static func numberedLine(_ line: String) -> (Int, String)? {
        var digits = ""
        var index = line.startIndex
        while index < line.endIndex, line[index].isNumber {
            digits.append(line[index])
            index = line.index(after: index)
        }
        guard !digits.isEmpty, let number = Int(digits), index < line.endIndex else { return nil }
        guard ".):".contains(line[index]) else { return nil }

        let text = line[line.index(after: index)...].trimmingCharacters(in: .whitespaces)
        return (number, text)
    }
}
