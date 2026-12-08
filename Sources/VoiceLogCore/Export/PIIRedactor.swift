import Foundation

/// Options controlling which sensitive entities are redacted before sharing or exporting a meeting.
public struct RedactionOptions: Equatable, Sendable {
    public var redactPhones: Bool
    public var redactEmails: Bool
    public var redactCardsAndIDs: Bool
    public var redactAPIKeys: Bool
    public var anonymizeSpeakers: Bool
    public var customTerms: [String]

    public init(
        redactPhones: Bool = true,
        redactEmails: Bool = true,
        redactCardsAndIDs: Bool = true,
        redactAPIKeys: Bool = true,
        anonymizeSpeakers: Bool = false,
        customTerms: [String] = []
    ) {
        self.redactPhones = redactPhones
        self.redactEmails = redactEmails
        self.redactCardsAndIDs = redactCardsAndIDs
        self.redactAPIKeys = redactAPIKeys
        self.anonymizeSpeakers = anonymizeSpeakers
        self.customTerms = customTerms
    }
}

/// Non-destructive local PII redactor that masks phone numbers, email addresses, ID/card numbers,
/// API keys, speaker names, and user-specified confidential terms before external sharing.
public enum PIIRedactor {

    public static func redact(
        text: String,
        options: RedactionOptions = RedactionOptions()
    ) -> (text: String, count: Int) {
        guard !text.isEmpty else { return (text, 0) }
        var result = text
        var total = 0

        if options.redactAPIKeys {
            let apiPatterns = [
                #"\bsk-[A-Za-z0-9_\-]{16,}\b"#,
                #"\bgh[pousr]_[A-Za-z0-9_]{20,}\b"#,
                #"\bxox[baprs]-[A-Za-z0-9\-]{12,}\b"#,
                #"\bAKIA[0-9A-Z]{16}\b"#,
            ]
            for pattern in apiPatterns {
                let (next, hits) = replaceRegex(pattern, in: result, with: "[API-KEY]")
                result = next
                total += hits
            }
        }

        if options.redactEmails {
            let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
            let (next, hits) = replaceRegex(
                emailPattern, in: result, with: L10n.tr("redact.placeholder.email"))
            result = next
            total += hits
        }

        if options.redactCardsAndIDs {
            // 16-digit payment cards (4-4-4-4) & Korean RRN (6-7 digits)
            let idPatterns = [
                #"\b\d{4}[-\s]\d{4}[-\s]\d{4}[-\s]\d{4}\b"#,
                #"\b\d{6}-[1-4]\d{6}\b"#,
            ]
            for pattern in idPatterns {
                let (next, hits) = replaceRegex(
                    pattern, in: result, with: L10n.tr("redact.placeholder.id"))
                result = next
                total += hits
            }
        }

        if options.redactPhones {
            // Korean mobile/landline (010-1234-5678, 02-123-4567) & international/US numbers
            let phonePatterns = [
                #"(?:\+82[-\s]?10|\b01[016789])[-\s]?\d{3,4}[-\s]?\d{4}\b"#,
                #"\b0[2-6][0-9]?-\d{3,4}-\d{4}\b"#,
                #"(?:\+1[-\s]?)?\(?\d{3}\)?[-\s.]\d{3}[-\s.]\d{4}\b"#,
            ]
            for pattern in phonePatterns {
                let (next, hits) = replaceRegex(
                    pattern, in: result, with: L10n.tr("redact.placeholder.phone"))
                result = next
                total += hits
            }
        }

        let cleanCustom = options.customTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }

        for term in cleanCustom {
            let escaped = NSRegularExpression.escapedPattern(for: term)
            let (next, hits) = replaceRegex(
                escaped, in: result, with: L10n.tr("redact.placeholder.custom"),
                caseInsensitive: true)
            result = next
            total += hits
        }

        return (result, total)
    }

    /// Returns a redacted non-destructive copy of `recording` along with total masked occurrences.
    public static func redact(
        recording: Recording,
        options: RedactionOptions = RedactionOptions()
    ) -> (recording: Recording, redactionCount: Int) {
        var copy = recording
        var total = 0

        // Optional speaker anonymization (Speaker A, Speaker B, ...)
        var speakerReplacements: [(original: String, alias: String)] = []
        if options.anonymizeSpeakers {
            var letterIdx = 0
            copy.speakers = recording.speakers.map { speaker in
                let alias = speakerAlias(index: letterIdx)
                letterIdx += 1
                let orig = speaker.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                if orig.count >= 2 && orig != L10n.tr("나") && orig.lowercased() != "me" {
                    speakerReplacements.append((orig, alias))
                }
                var updated = speaker
                updated.displayName = alias
                return updated
            }
            speakerReplacements.sort { $0.original.count > $1.original.count }
        }

        func transform(_ text: String) -> String {
            var current = text
            for (orig, alias) in speakerReplacements {
                let escaped = NSRegularExpression.escapedPattern(for: orig)
                let (next, hits) = replaceRegex(
                    escaped, in: current, with: alias, caseInsensitive: true)
                current = next
                total += hits
            }
            let (redacted, hits) = redact(text: current, options: options)
            total += hits
            return redacted
        }

        copy.title = transform(copy.title)
        copy.segments = copy.segments.map { seg in
            var s = seg
            s.text = transform(s.text)
            return s
        }
        if let notes = copy.notes {
            copy.notes = notes.map { note in
                var n = note
                n.text = transform(n.text)
                return n
            }
        }
        if let memo = copy.userMemo {
            copy.userMemo = transform(memo)
        }
        if let actions = copy.actionItems {
            copy.actionItems = actions.map { item in
                var a = item
                a.text = transform(a.text)
                if let owner = a.owner { a.owner = transform(owner) }
                return a
            }
        }

        return (copy, total)
    }

    // MARK: - Helpers

    private static func speakerAlias(index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let letter =
            index < letters.count
            ? String(letters[index])
            : "\(index + 1)"
        return L10n.tr("redact.speakerAlias", letter)
    }

    private static func replaceRegex(
        _ pattern: String,
        in input: String,
        with replacement: String,
        caseInsensitive: Bool = false
    ) -> (String, Int) {
        let opts: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: opts) else {
            return (input, 0)
        }
        let range = NSRange(input.startIndex..., in: input)
        let count = regex.numberOfMatches(in: input, options: [], range: range)
        guard count > 0 else { return (input, 0) }
        let safeReplacement = NSRegularExpression.escapedTemplate(for: replacement)
        let output = regex.stringByReplacingMatches(
            in: input, options: [], range: range, withTemplate: safeReplacement)
        return (output, count)
    }
}
