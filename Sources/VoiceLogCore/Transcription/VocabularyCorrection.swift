import Foundation

/// Rewrites near-misses of vocabulary terms in a finished transcript.
///
/// The obvious way to apply a glossary is to hand it to the recogniser before it listens, and
/// both engines accept something of the sort. Neither worked. Whisper's decoder prompt took a
/// 3.7-second Korean clip from 8 timed words to none at all — and word timings are what this
/// app attributes speakers with, so that is not a trade worth making. Apple's contextual
/// strings changed the transcript by not one character.
///
/// So the terms are applied afterwards, to text that already exists. Timings survive except
/// where a term is rejoined from several words; it behaves the same on every engine, including
/// the one whose vocabulary API lives on a code path this app does not use; and — the part that
/// matters most — it can be verified without a model, a microphone, or a download.
///
/// The bar for rewriting is deliberately high. A glossary that changes a word the speaker
/// actually said is worse than one that misses a correction: the reader has no way to tell it
/// happened, whereas an uncorrected name is at least visibly wrong.
public enum VocabularyCorrection {

    /// How alike a run of words and a term must be, in jamo, before one replaces the other.
    ///
    /// Comparison happens on decomposed characters rather than whole syllables. "나무진" and
    /// "남우진" differ in two of three syllables — 0.33 alike, indistinguishable from noise —
    /// but in one of eight jamo, which is 0.88 and unmistakable. Syllable-level comparison
    /// cannot separate a near-miss from an unrelated word in Korean at all.
    public static let similarityThreshold = 0.75

    /// Shortest term worth correcting, in jamo.
    ///
    /// Below this, fuzzy matching does more harm than good: at two or three letters most of the
    /// language sits one edit away from the rest, and a glossary would start rewriting ordinary
    /// speech into names nobody said.
    public static let minimumJamoLength = 4

    /// How many consecutive words may be joined to match one term.
    ///
    /// A recogniser that has not met a coined name splits it — "하늘봄" came back as "하늘 봄" —
    /// so single words are not enough. Kept small because every extra word multiplies the
    /// chance of gluing together a phrase the speaker meant as separate words.
    public static let maximumWordSpan = 3

    /// The transcript with vocabulary terms restored.
    public static func apply(_ words: [TimedWord], vocabulary: Vocabulary) -> [TimedWord] {
        guard !words.isEmpty else { return words }

        // Tier 1: Explicit pattern replacements (100% precision)
        let wordsAfterReplacements = applyReplacements(words, replacements: vocabulary.activeReplacements)

        // Tier 2: Jamo-level fuzzy correction
        return applyFuzzyMatching(wordsAfterReplacements, phrases: vocabulary.phrases)
    }

    /// Applies the exact same 2-stage vocabulary correction to plain text (e.g. Cohere Transcribe 2
    /// dictation output that does not carry word timestamps).
    public static func apply(to text: String, vocabulary: Vocabulary) -> String {
        guard !vocabulary.isEmpty else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }

        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { return text }
        let synthetic: [TimedWord] = parts.enumerated().map { index, word in
            let start = Double(index) * 0.1
            return TimedWord(
                text: index == 0 ? word : " " + word,
                range: TimeRange(start: start, end: start + 0.1))
        }
        return apply(synthetic, vocabulary: vocabulary).map(\.text).joined()
    }

    /// Rewrites explicit misrecognition patterns (e.g. "기톱" -> "GitHub", "피아을" -> "PR").
    public static func applyReplacements(
        _ words: [TimedWord],
        replacements: [(pattern: String, replacement: String)]
    ) -> [TimedWord] {
        guard !words.isEmpty, !replacements.isEmpty else { return words }

        var result: [TimedWord] = []
        var index = 0

        while index < words.count {
            var matched = false
            for span in (1...min(maximumWordSpan, words.count - index)).reversed() {
                let slice = words[index..<(index + span)]
                let pieces = slice.map { $0.text.trimmingCharacters(in: .whitespaces) }
                let candidateNoSpace = pieces.joined()
                let candidateWithSpace = pieces.joined(separator: " ")

                let lastWordStart = pieces.dropLast().reduce(0) { $0 + $1.count }

                for rule in replacements {
                    let patNoSpace = rule.pattern.filter { !$0.isWhitespace }
                    guard !patNoSpace.isEmpty else { continue }
                    // The pattern must reach into the last word of the span, otherwise
                    // the span is consuming trailing words that never touched the pattern.
                    guard patNoSpace.count > lastWordStart else { continue }

                    var suffix: String?
                    if span == 1 {
                        let wordText = pieces[0]
                        if wordText.caseInsensitiveCompare(rule.pattern) == .orderedSame {
                            suffix = ""
                        } else if wordText.count > rule.pattern.count &&
                            wordText.prefix(rule.pattern.count).caseInsensitiveCompare(rule.pattern) == .orderedSame {
                            suffix = String(wordText.dropFirst(rule.pattern.count))
                        }
                    } else {
                        if candidateWithSpace.caseInsensitiveCompare(rule.pattern) == .orderedSame ||
                            candidateNoSpace.caseInsensitiveCompare(patNoSpace) == .orderedSame {
                            suffix = ""
                        } else if candidateNoSpace.count > patNoSpace.count &&
                            candidateNoSpace.prefix(patNoSpace.count).caseInsensitiveCompare(patNoSpace) == .orderedSame {
                            suffix = String(candidateNoSpace.dropFirst(patNoSpace.count))
                        }
                    }

                    if let suffix {
                        let leading = words[index].text.hasPrefix(" ") ? " " : ""
                        let last = words[index + span - 1]
                        result.append(
                            TimedWord(
                                text: leading + rule.replacement + suffix,
                                range: TimeRange(start: words[index].range.start, end: last.range.end)))
                        index += span
                        matched = true
                        break
                    }
                }
                if matched { break }
            }

            if !matched {
                result.append(words[index])
                index += 1
            }
        }

        return result
    }

    /// Fuzzy jamo matching for coined names and near-misses.
    private static func applyFuzzyMatching(_ words: [TimedWord], phrases: [String]) -> [TimedWord] {
        let terms = phrases.map { (text: $0, jamo: jamo($0)) }
            .filter { $0.jamo.count >= minimumJamoLength }
        guard !terms.isEmpty, !words.isEmpty else { return words }

        var result: [TimedWord] = []
        var index = 0
        while index < words.count {
            if let match = bestMatch(in: words, from: index, terms: terms) {
                // The leading space belongs to the position rather than the word: dropping it
                // here would run this term into the one before it.
                let leading = words[index].text.hasPrefix(" ") ? " " : ""
                let last = words[index + match.span - 1]
                result.append(
                    TimedWord(
                        text: leading + match.text + match.suffix,
                        range: TimeRange(start: words[index].range.start, end: last.range.end)))
                index += match.span
            } else {
                result.append(words[index])
                index += 1
            }
        }
        return result
    }

    // MARK: - Matching

    private static func bestMatch(
        in words: [TimedWord],
        from index: Int,
        terms: [(text: String, jamo: [Unicode.Scalar])]
    ) -> (text: String, suffix: String, span: Int)? {
        var best: (text: String, suffix: String, span: Int, score: Double)?

        for span in 1...min(maximumWordSpan, words.count - index) {
            let pieces = words[index..<(index + span)]
                .map { $0.text.trimmingCharacters(in: .whitespaces) }
            let candidate = Array(pieces.joined())
            // Where the last word of the span begins. The matched term has to reach past this,
            // or the span is consuming a word it never touched — which is how "하늘봄" once
            // swallowed the "프로젝트" after it and handed it back as an ending.
            let lastWordStart = pieces.dropLast().reduce(0) { $0 + $1.count }

            for term in terms {
                // One word that is already the term: replacing it would be a no-op that only
                // risks the timing. Only at span 1 — across several words an exact match is the
                // split-term case, which is precisely what needs rejoining.
                if span == 1 && String(candidate) == term.text { return nil }

                // Korean glues particles and copulas onto the noun, so the term is compared
                // against the *front* of the word and whatever trails it is kept: "이선영입니다"
                // is "이선형" plus "입니다", and scoring the whole thing buried a one-jamo
                // difference under an ending that was never in dispute.
                for length in 1...candidate.count {
                    guard length > lastWordStart else { continue }
                    let prefix = Array(candidate[0..<length])
                    let prefixJamo = jamo(String(prefix))
                    guard prefixJamo.count >= minimumJamoLength else { continue }

                    let score = similarity(prefixJamo, term.jamo)
                    guard score >= similarityThreshold else { continue }

                    // Joining words is for a term the recogniser split apart, where every word
                    // is part of the term. If dropping the leading word scores at least as
                    // well, that word is not part of it, and consuming it would delete
                    // something the speaker said.
                    if span > 1,
                        bestScoreDroppingLeadingWord(pieces: pieces, term: term.jamo) >= score
                    {
                        continue
                    }

                    // Ties go to the longer span, then to the longer prefix: the first rejoins a
                    // split term rather than rewriting half of it, the second prefers consuming
                    // the misheard part over leaving a fragment of it in the ending.
                    let suffix = String(candidate[length...])
                    if best == nil || score > best!.score
                        || (score == best!.score
                            && (span > best!.span
                                || (span == best!.span && suffix.count < best!.suffix.count)))
                    {
                        best = (term.text, suffix, span, score)
                    }
                }
            }
        }

        guard let best else { return nil }
        return (best.text, best.suffix, best.span)
    }

    /// The best this term scores against the same run of words with the leading one removed.
    ///
    /// The guard this serves exists because of a real transcript: the recogniser wrote
    /// "DB 스키마" correctly, and a glossary holding 스키마 replaced both words with 스키마 —
    /// the DB simply gone. Joined, "DB스키마" differs from the term by two Latin letters, which
    /// is enough to clear the threshold, and the longer span then won on the tie-break.
    ///
    /// Dropping the leading word is the test for whether it belongs to the term at all. For a
    /// split term it does: "하늘 봄" without 하늘 leaves 봄, which resembles 하늘봄 far less than
    /// the whole does, so the span survives. For DB it does not: 스키마 alone is a perfect
    /// match, so the span is refused and DB is left where the speaker put it.
    ///
    /// - Returns: 0 when nothing after the first word is long enough to compare, which lets
    ///   every span through — the same outcome as before this guard existed.
    private static func bestScoreDroppingLeadingWord(
        pieces: [String], term: [Unicode.Scalar]
    ) -> Double {
        let tail = Array(pieces.dropFirst().joined())
        guard !tail.isEmpty else { return 0 }

        var best = 0.0
        for length in 1...tail.count {
            let prefixJamo = jamo(String(tail[0..<length]))
            guard prefixJamo.count >= minimumJamoLength else { continue }
            best = max(best, similarity(prefixJamo, term))
        }
        return best
    }

    /// Canonical decomposition, lowercased, with whitespace removed.
    ///
    /// NFD splits a Hangul syllable into its jamo, which is what makes a one-letter difference
    /// measurable. Latin text passes through with its accents separated, for the same reason.
    ///
    /// Unicode scalars, not `Character`. A `Character` is a grapheme cluster, and decomposed
    /// jamo cluster straight back into whole syllables — "남우진" stays three Characters however
    /// it is normalised, and comparing those recovers none of the resolution this depends on.
    /// As scalars it is the eight jamo the comparison actually needs.
    private static func jamo(_ text: String) -> [Unicode.Scalar] {
        text.lowercased()
            .decomposedStringWithCanonicalMapping
            .unicodeScalars
            .filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    /// 1 for identical, 0 for entirely different: edit distance over the longer of the two.
    private static func similarity(_ lhs: [Unicode.Scalar], _ rhs: [Unicode.Scalar]) -> Double {
        let longest = max(lhs.count, rhs.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(editDistance(lhs, rhs)) / Double(longest)
    }

    /// Levenshtein distance, two rows at a time.
    ///
    /// Terms and spoken words are both short, so the full matrix would be a needless allocation
    /// — and there is one of these per word, per term, per span length.
    private static func editDistance(_ lhs: [Unicode.Scalar], _ rhs: [Unicode.Scalar]) -> Int {
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }

        var previous = Array(0...rhs.count)
        var current = [Int](repeating: 0, count: rhs.count + 1)

        for i in 1...lhs.count {
            current[0] = i
            for j in 1...rhs.count {
                let substitution = previous[j - 1] + (lhs[i - 1] == rhs[j - 1] ? 0 : 1)
                current[j] = min(substitution, previous[j] + 1, current[j - 1] + 1)
            }
            swap(&previous, &current)
        }
        return previous[rhs.count]
    }
}
