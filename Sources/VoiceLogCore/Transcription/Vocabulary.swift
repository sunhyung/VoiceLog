import Foundation

/// One term the recogniser should be biased toward.
///
/// Carries an identifier so the settings UI can edit a term in place. Editing by position breaks
/// the moment a list is reordered, and editing by text cannot rename anything.
public struct VocabularyEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var text: String

    public init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

/// A rule to explicitly replace a known misrecognition pattern with the intended word.
///
/// For example, mapping "기톱" to "GitHub", "피아을" to "PR", or "백앤드" to "백엔드".
public struct VocabularyReplacement: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var pattern: String
    public var replacement: String

    public init(id: UUID = UUID(), pattern: String, replacement: String) {
        self.id = id
        self.pattern = pattern
        self.replacement = replacement
    }
}

/// Names, jargon and product terms a recording is expected to contain.
///
/// What a meeting transcript gets wrong is rarely grammar; it is the proper nouns the model has
/// never seen — a colleague's name, an internal project, an acronym. Engines that can be told
/// about them in advance get markedly closer, and without this the user corrects the same name
/// by hand in every single recording.
public struct Vocabulary: Codable, Hashable, Sendable {
    public var entries: [VocabularyEntry]
    public var replacements: [VocabularyReplacement]

    public init(entries: [VocabularyEntry] = [], replacements: [VocabularyReplacement] = []) {
        self.entries = entries
        self.replacements = replacements
    }

    public init(terms: [String], replacements: [VocabularyReplacement] = []) {
        self.entries = terms.map { VocabularyEntry(text: $0) }
        self.replacements = replacements
    }

    enum CodingKeys: String, CodingKey {
        case entries
        case replacements
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.entries = try container.decodeIfPresent([VocabularyEntry].self, forKey: .entries) ?? []
        self.replacements = try container.decodeIfPresent([VocabularyReplacement].self, forKey: .replacements) ?? []
    }

    public var isEmpty: Bool { phrases.isEmpty && activeReplacements.isEmpty }

    /// The terms as the engines should receive them: trimmed, blanks removed, duplicates gone,
    /// in the order the user put them.
    ///
    /// De-duplication ignores case, but the user's own spelling survives — the capitalisation of
    /// a product name is part of getting it right, and the engines are being told what to write
    /// as much as what to listen for.
    public var phrases: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in entries {
            let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { continue }
            result.append(text)
        }
        return result
    }

    /// Cleaned, non-empty replacement rules in order, deduplicated on the source pattern.
    public var activeReplacements: [(pattern: String, replacement: String)] {
        var seen: Set<String> = []
        var result: [(pattern: String, replacement: String)] = []
        for item in replacements {
            let pat = item.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            let rep = item.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pat.isEmpty, !rep.isEmpty, seen.insert(pat.lowercased()).inserted else { continue }
            result.append((pattern: pat, replacement: rep))
        }
        return result
    }
}

/// Builds the prompt string a Whisper-style decoder takes as context.
public enum VocabularyPrompt {

    /// Roughly how much text fits in the prompt slot.
    ///
    /// WhisperKit reserves `(maxTokenContext / 2) - 1` = 223 tokens for a prompt. Tokens are not
    /// characters, and for Korean the ratio is nowhere near one, so this is a conservative bound
    /// stated in the unit the caller actually has. Coming in under the real limit costs a few
    /// terms; going over means WhisperKit does the trimming, which is worse — see below.
    public static let defaultCharacterLimit = 220

    /// The terms as a single line of context, or `nil` when there is nothing to say.
    ///
    /// Trims from the end, keeping the terms entered first. That is deliberately the opposite of
    /// what WhisperKit does with an over-long prompt: it keeps the *last* 223 tokens, so leaving
    /// the trimming to it would silently discard the top of the list — the terms someone
    /// bothered to put first. Terms are never split, since half a name biases the recogniser
    /// toward a word nobody said.
    public static func text(
        for phrases: [String],
        characterLimit: Int = defaultCharacterLimit
    ) -> String? {
        let separator = ", "
        var result = ""
        for phrase in phrases {
            let addition = result.isEmpty ? phrase : separator + phrase
            guard result.count + addition.count <= characterLimit else { continue }
            result += addition
        }
        return result.isEmpty ? nil : result
    }
}
