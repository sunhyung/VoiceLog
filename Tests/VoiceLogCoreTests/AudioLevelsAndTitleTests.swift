import AVFoundation
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("AudioLevels & Title Generation")
struct AudioLevelsAndTitleTests {

    @Test("normalizedLevel maps silence to 0, speech RMS to mid-range, and loud peaks to 1")
    func normalizedLevelMapping() {
        #expect(AudioLevels.normalizedLevel(fromRMS: 0) == 0)
        #expect(AudioLevels.normalizedLevel(fromRMS: 0.0001) == 0)

        let speech = AudioLevels.normalizedLevel(fromRMS: 0.05)  // ~ -26 dBFS
        #expect(speech > 0.45 && speech < 0.70)

        let loud = AudioLevels.normalizedLevel(fromRMS: 0.9)  // ~ -0.9 dBFS
        #expect(loud == 1.0)
    }

    @Test("normalizedLevel computes RMS directly from an AVAudioPCMBuffer")
    func normalizedLevelFromBuffer() {
        let buffer = AVAudioPCMBuffer(
            pcmFormat: CanonicalAudio.processingFormat, frameCapacity: 1600)!
        buffer.frameLength = 1600
        let dst = buffer.floatChannelData![0]
        for i in 0..<1600 {
            dst[i] = 0.1 * sin(Float(2.0 * Double.pi * 400.0 * Double(i) / 16_000.0))
        }
        let level = AudioLevels.normalizedLevel(from: buffer)
        #expect(level > 0.5 && level < 0.8)
    }

    @Test("cleanGeneratedTitle strips markdown, quotes, label prefixes, and extra lines")
    func cleansGeneratedTitles() {
        #expect(
            PromptLibrary.cleanGeneratedTitle("## \"백엔드 API 스펙 확정 회의\"\n추가 설명")
                == "백엔드 API 스펙 확정 회의")
        #expect(
            PromptLibrary.cleanGeneratedTitle("제목: **Q4 가격 정책 논의.**")
                == "Q4 가격 정책 논의")
        #expect(
            PromptLibrary.cleanGeneratedTitle("Title: 'Mobile Launch Sync'")
                == "Mobile Launch Sync")
        #expect(PromptLibrary.cleanGeneratedTitle("   \n  ") == nil)

        let overlong = String(repeating: "가", count: 80)
        let trimmed = PromptLibrary.cleanGeneratedTitle(overlong, maxLength: 30)
        #expect(trimmed?.count == 30)
    }
}
