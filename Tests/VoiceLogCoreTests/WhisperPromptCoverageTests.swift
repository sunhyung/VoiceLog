import Foundation
import Testing

@testable import VoiceLogCore

@Suite("WhisperTranscriber prompt coverage")
struct WhisperPromptCoverageTests {

    private func word(at start: TimeInterval) -> TimedWord {
        TimedWord(text: " 단어", range: TimeRange(start: start, end: start + 0.4))
    }

    @Test("a 90-minute decode with words in only nine windows is flagged as sparse")
    func sparseLongDecodeIsFlagged() {
        let words = (0..<9).map { word(at: TimeInterval($0) * 30 + 1) }
        let coverage = WhisperTranscriber.windowCoverage(of: words, duration: 90 * 60)
        #expect(coverage < WhisperTranscriber.minPromptedCoverage)
    }

    @Test("a decode with words throughout passes")
    func denseDecodePasses() {
        let words = stride(from: 0.0, to: 5_400, by: 10).map { word(at: $0) }
        let coverage = WhisperTranscriber.windowCoverage(of: words, duration: 5_400)
        #expect(coverage >= 0.99)
    }

    @Test("short clips and unknown durations are never flagged")
    func shortClipsAreExempt() {
        #expect(WhisperTranscriber.windowCoverage(of: [], duration: 60) == 1)
        #expect(WhisperTranscriber.windowCoverage(of: [], duration: nil) == 1)
    }
}
