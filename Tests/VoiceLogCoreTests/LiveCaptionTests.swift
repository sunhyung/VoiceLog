import Foundation
import Testing

@testable import VoiceLogCore

@Suite("LiveCaptionBuffer")
struct LiveCaptionBufferTests {

    @Test("a fresh buffer shows nothing")
    func startsEmpty() {
        let buffer = LiveCaptionBuffer()

        #expect(buffer.isEmpty)
        #expect(buffer.displayText == "")
    }

    @Test("a volatile guess is shown while it is being spoken")
    func showsVolatile() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("안녕", isFinal: false)

        #expect(buffer.displayText == "안녕")
        #expect(!buffer.isEmpty)
    }

    @Test("each volatile guess replaces the last, rather than stuttering")
    func volatileReplaces() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("안녕", isFinal: false)
        buffer.accept("안녕하", isFinal: false)
        buffer.accept("안녕하세요", isFinal: false)

        // Appending instead would read "안녕 안녕하 안녕하세요".
        #expect(buffer.displayText == "안녕하세요")
    }

    @Test("a final result settles and clears the guess it replaces")
    func finalSupersedesVolatile() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("안녕하", isFinal: false)
        buffer.accept("안녕하세요", isFinal: true)

        #expect(buffer.finalized == "안녕하세요")
        #expect(buffer.volatileText == "")
        // Left in place, the guess would be read a second time.
        #expect(buffer.displayText == "안녕하세요")
    }

    @Test("final results accumulate, so nothing said is lost")
    func finalsAccumulate() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("안녕하세요", isFinal: true)
        buffer.accept("반갑습니다", isFinal: true)

        // Replacing instead would discard the meeting one sentence at a time.
        #expect(buffer.displayText == "안녕하세요 반갑습니다")
    }

    @Test("settled text and the current guess appear together, in that order")
    func combinesFinalAndVolatile() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("안녕하세요", isFinal: true)
        buffer.accept("배포는", isFinal: false)

        #expect(buffer.displayText == "안녕하세요 배포는")
    }

    @Test("a full exchange reads as one continuous caption")
    func realisticSequence() {
        var buffer = LiveCaptionBuffer()
        for guess in ["안", "안녕", "안녕하세요"] { buffer.accept(guess, isFinal: false) }
        buffer.accept("안녕하세요.", isFinal: true)
        for guess in ["배포", "배포는 화"] { buffer.accept(guess, isFinal: false) }
        buffer.accept("배포는 화요일입니다.", isFinal: true)

        #expect(buffer.displayText == "안녕하세요. 배포는 화요일입니다.")
        #expect(buffer.volatileText == "")
    }

    @Test("an empty final result drops the guess instead of settling noise")
    func emptyFinalDiscardsGuess() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("어", isFinal: false)
        buffer.accept("", isFinal: true)

        #expect(buffer.isEmpty)
        #expect(buffer.displayText == "")
    }

    @Test("whitespace around a result is trimmed rather than doubling the gaps")
    func trimsWhitespace() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("  안녕하세요  ", isFinal: true)
        buffer.accept("\n반갑습니다\n", isFinal: true)

        #expect(buffer.displayText == "안녕하세요 반갑습니다")
    }

    @Test("resetting clears both halves for the next recording")
    func resetClears() {
        var buffer = LiveCaptionBuffer()
        buffer.accept("안녕하세요", isFinal: true)
        buffer.accept("배포는", isFinal: false)
        buffer.reset()

        #expect(buffer.isEmpty)
        #expect(buffer == LiveCaptionBuffer())
    }
}

@Suite("LiveCaptionBuffer.tail")
struct LiveCaptionTailTests {

    private func buffer(_ text: String) -> LiveCaptionBuffer {
        var buffer = LiveCaptionBuffer()
        buffer.accept(text, isFinal: true)
        return buffer
    }

    @Test("a caption shorter than the window is shown whole")
    func shortTextUntouched() {
        #expect(buffer("안녕하세요").tail(limit: 40) == "안녕하세요")
    }

    @Test("a long caption keeps its most recent words")
    func keepsRecentWords() {
        let text = "하나 둘 셋 넷 다섯 여섯 일곱 여덟 아홉 열"
        let tail = buffer(text).tail(limit: 12)

        #expect(tail.count <= 12)
        #expect(text.hasSuffix(tail))
    }

    @Test("the window opens on a word boundary, not mid-word")
    func cutsOnWordBoundary() {
        let tail = buffer("hello wonderful world").tail(limit: 12)

        // A raw cut would start inside "wonderful".
        #expect(!tail.hasPrefix("derful"))
        #expect(tail == "world")
    }

    @Test("text with no spaces is cut by length rather than dropped")
    func fallsBackWithoutSpaces() {
        let tail = buffer(String(repeating: "가", count: 50)).tail(limit: 10)

        #expect(tail.count == 10)
    }

    @Test("a zero or negative window returns the caption unchanged")
    func nonPositiveLimit() {
        #expect(buffer("안녕하세요").tail(limit: 0) == "안녕하세요")
    }
}
