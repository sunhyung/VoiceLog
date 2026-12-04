import Foundation

/// Filters residual speakerphone-echo segments out of the microphone track after transcription.
///
/// Even after pre-STT pure-echo masking, faint speakerphone leakage can still survive alongside
/// pauses or soft speech and get transcribed on the microphone track as a duplicate of what
/// remote participants just said on the system track.
///
/// Every removal requires **both** acoustic evidence from ``EchoDetector/Analysis`` (confirming
/// speakerphone echo at that moment and that the mic was no louder than the room's leak gain)
/// **and** lexical overlap with concurrent system-track segments. When headphones are worn
/// (`analysis.isEchoPresent == false`), this filter is a complete no-op.
public enum EchoSegmentFilter {

    /// Maximum temporal margin around overlapping system segments (seconds).
    static let matchWindowSeconds: TimeInterval = 1.5
    /// Acoustic tail after a system segment ends; a mic line starting later than this is a
    /// human read-back rather than speaker echo.
    static let speakerTailSeconds: TimeInterval = 0.5
    /// Tight overlap window for very short 1–2 token echo scraps.
    static let scrapOverlapMarginSeconds: TimeInterval = 0.3

    static let longTokenCount = 8
    static let midTokenCount = 6
    static let minComparableTokens = 3

    static let longOverlapThreshold: Double = 0.60
    static let midOverlapThreshold: Double = 0.75
    static let shortOverlapThreshold: Double = 0.90
    static let pureOverlapThreshold: Double = 0.55
    static let joinedOverlapThreshold: Double = 0.75
    static let pureMinSharedTokens = 3

    /// Brief English and Korean user replies that must never be dropped as echo, even if the
    /// same word appeared in the remote participant's sentence.
    static let protectedAcknowledgements: Set<String> = [
        // English
        "yeah", "yes", "yep", "yup", "no", "nope", "right", "okay", "ok", "sure",
        "exactly", "true", "agreed", "fine", "great", "good", "thanks", "thank",
        "you", "please", "sorry", "absolutely", "definitely", "indeed", "correct",
        "cool", "perfect", "hi", "hello", "bye", "alright", "well", "so", "and",
        "but", "i", "me", "too", "also",
        // Korean
        "네", "예", "응", "어", "아니", "아니요", "아니오", "맞아", "맞아요", "맞습니다",
        "좋아", "좋아요", "좋습니다", "알겠어", "알겠어요", "알겠습니다", "감사합니다",
        "고마워", "고마워요", "죄송합니다", "안녕하세요", "안녕", "그렇죠", "그래요",
        "그래", "오케이", "괜찮아요", "괜찮습니다", "확인했습니다",
    ]

    /// Removes confirmed speakerphone-echo segments from `microphoneSegments`.
    ///
    /// - Parameters:
    ///   - microphoneSegments: Segments produced from the microphone track.
    ///   - systemSegments: Segments produced from the system-audio track.
    ///   - analysis: Acoustic echo analysis from ``EchoDetector``.
    /// - Returns: Microphone segments with confirmed speakerphone duplicates removed.
    public static func filter(
        microphoneSegments: [TranscriptSegment],
        systemSegments: [TranscriptSegment],
        analysis: EchoDetector.Analysis
    ) -> [TranscriptSegment] {
        guard analysis.isEchoPresent, !microphoneSegments.isEmpty, !systemSegments.isEmpty else {
            return microphoneSegments
        }

        let shiftedSystem: [TranscriptSegment]
        if analysis.offsetSeconds > 0 {
            shiftedSystem = systemSegments.map { seg in
                var copy = seg
                copy.range = TimeRange(
                    start: seg.range.start + analysis.offsetSeconds,
                    end: seg.range.end + analysis.offsetSeconds)
                return copy
            }
        } else {
            shiftedSystem = systemSegments
        }

        return microphoneSegments.filter { micSegment in
            !isEcho(micSegment, against: shiftedSystem, analysis: analysis)
        }
    }

    /// Returns `true` when both acoustic evidence and concurrent system-track wording confirm
    /// `segment` is a speakerphone duplicate of remote speech.
    static func isEcho(
        _ segment: TranscriptSegment,
        against systemSegments: [TranscriptSegment],
        analysis: EchoDetector.Analysis
    ) -> Bool {
        guard let span = analysis.evaluate(range: segment.range) else { return false }
        guard (span.correlated || span.inCorrelatedWindow), span.withinLeakLevel else {
            return false
        }

        let words = rawWords(in: segment.text)
        guard !words.isEmpty else { return false }

        // Never drop brief replies that are purely user acknowledgements.
        if words.count <= 2 && words.allSatisfy({ protectedAcknowledgements.contains($0) }) {
            return false
        }

        let micTokens = comparisonTokens(from: words)
        guard !micTokens.isEmpty else { return false }

        // Pure acoustic echo: the mic closely followed the system track at the room's leak
        // level and shares enough tokens with an overlapping system segment.
        if span.isPureEcho && micTokens.count >= minComparableTokens {
            let overlapping = systemSegments.filter {
                $0.range.start < segment.range.end && $0.range.end > segment.range.start
            }
            for sys in overlapping {
                let sysTokens = comparisonTokens(in: sys.text)
                let shared = sharedTokenCount(micTokens, sysTokens)
                let overlap = tokenOverlap(micTokens, sysTokens)
                if shared >= pureMinSharedTokens && overlap >= pureOverlapThreshold {
                    return true
                }
            }
        }

        // Nearby system segments that this mic line could acoustically echo: overlapping in time
        // and started before the remote line + speaker tail ended.
        let near = systemSegments.filter { sys in
            segment.range.start <= sys.range.end + matchWindowSeconds
                && segment.range.end >= sys.range.start - matchWindowSeconds
                && segment.range.start < sys.range.end + speakerTailSeconds
        }
        guard !near.isEmpty else { return false }

        // Very short scraps (1–2 tokens): require pure audio echo and exact containment inside
        // an immediately overlapping system segment.
        if micTokens.count < minComparableTokens {
            guard span.isPureEcho else { return false }
            let tight = near.filter { sys in
                segment.range.start < sys.range.end + scrapOverlapMarginSeconds
                    && segment.range.end > sys.range.start - scrapOverlapMarginSeconds
            }
            return tight.contains { sys in
                let sysSet = Set(comparisonTokens(in: sys.text))
                return micTokens.allSatisfy { sysSet.contains($0) }
            }
        }

        // Short segments (3–5 tokens): require very high overlap against a single system segment.
        if micTokens.count < midTokenCount {
            let threshold = span.isPureEcho ? midOverlapThreshold : shortOverlapThreshold
            return near.contains { sys in
                let sysTokens = comparisonTokens(in: sys.text)
                return sysTokens.count >= minComparableTokens
                    && tokenOverlap(micTokens, sysTokens) >= threshold
            }
        }

        // Medium (6–7) and long (8+) segments.
        let requiredOverlap =
            micTokens.count < longTokenCount ? midOverlapThreshold : longOverlapThreshold
        var bestSingle: Double = 0
        for sys in near {
            let sysTokens = comparisonTokens(in: sys.text)
            guard sysTokens.count >= minComparableTokens else { continue }
            bestSingle = max(bestSingle, tokenOverlap(micTokens, sysTokens))
        }
        if bestSingle >= requiredOverlap {
            return true
        }

        // A single echoed sentence can be split across two system segments (or vice versa)
        // because Whisper chooses different pause boundaries on each track.
        if micTokens.count >= longTokenCount && near.count > 1 {
            let joinedTokens = near.flatMap { comparisonTokens(in: $0.text) }
            if tokenOverlap(micTokens, joinedTokens) >= joinedOverlapThreshold {
                return true
            }
        }

        return false
    }

    // MARK: - Tokenization & Overlap

    /// Extracts lowercased alphanumeric/letter words without punctuation.
    static func rawWords(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for scalar in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                words.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    /// Converts text into comparison tokens resilient to Korean spacing variance and unspaced CJK.
    ///
    /// - Latin/numeric words stay whole tokens (`"github"`).
    /// - Hangul words of length ≥ 2 become overlapping 2-syllable bigrams so `"현대 오토에버"`
    ///   and `"현대오토에버"` achieve high overlap despite Whisper spacing differences.
    /// - Han/Hiragana/Katakana characters become individual character tokens.
    static func comparisonTokens(in text: String) -> [String] {
        comparisonTokens(from: rawWords(in: text))
    }

    private static func comparisonTokens(from words: [String]) -> [String] {
        var result: [String] = []
        result.reserveCapacity(words.count * 2)
        for word in words {
            if containsHangul(word) {
                let chars = Array(word)
                if chars.count <= 2 {
                    result.append(word)
                } else {
                    for i in 0..<(chars.count - 1) {
                        result.append(String(chars[i...i + 1]))
                    }
                }
            } else if containsCJKIdeographOrKana(word) {
                for ch in word {
                    result.append(String(ch))
                }
            } else {
                result.append(word)
            }
        }
        return result
    }

    /// Multiset overlap ratio: shared token count divided by `min(a.count, b.count)`.
    static func tokenOverlap(_ a: [String], _ b: [String]) -> Double {
        let denom = min(a.count, b.count)
        guard denom > 0 else { return 0 }
        return Double(sharedTokenCount(a, b)) / Double(denom)
    }

    /// Multiset intersection count between two token arrays.
    static func sharedTokenCount(_ a: [String], _ b: [String]) -> Int {
        var remaining: [String: Int] = [:]
        remaining.reserveCapacity(b.count)
        for token in b { remaining[token, default: 0] += 1 }

        var shared = 0
        for token in a {
            if let count = remaining[token], count > 0 {
                shared += 1
                remaining[token] = count - 1
            }
        }
        return shared
    }

    private static func containsHangul(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0xAC00...0xD7A3).contains(v)
                || (0x1100...0x11FF).contains(v)
                || (0x3130...0x318F).contains(v)
        }
    }

    private static func containsCJKIdeographOrKana(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x4E00...0x9FFF).contains(v)
                || (0x3040...0x309F).contains(v)
                || (0x30A0...0x30FF).contains(v)
        }
    }
}
