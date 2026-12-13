import AVFoundation
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("AudioPreprocessor")
struct AudioPreprocessorTests {

    private func makeBuffer(frames: Int, sampleRate: Double = 16_000) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }

    @Test("processing an empty buffer does not crash")
    func emptyBufferIsSafe() {
        let buffer = makeBuffer(frames: 0)
        AudioPreprocessor.processBuffer(buffer)
        #expect(buffer.frameLength == 0)
    }

    @Test("processing preserves frame length and duration exactly (file time == session time)")
    func preservesExactFramesAndDuration() {
        let frames = 16_000 * 3 // 3 seconds
        let buffer = makeBuffer(frames: frames)
        let samples = buffer.floatChannelData![0]

        // 400 Hz tone at 0.3 amplitude
        for i in 0..<frames {
            samples[i] = 0.3 * sin(Float(2.0 * Double.pi * 400.0 * Double(i) / 16_000.0))
        }

        AudioPreprocessor.processBuffer(buffer)

        #expect(buffer.frameLength == AVAudioFrameCount(frames))
    }

    @Test("80 Hz high-pass filter strongly attenuates 30 Hz sub-speech rumble while preserving 500 Hz speech")
    func highPassAttenuatesRumble() {
        let frames = 16_000 // 1 second
        let buffer30Hz = makeBuffer(frames: frames)
        let buffer500Hz = makeBuffer(frames: frames)

        let s30 = buffer30Hz.floatChannelData![0]
        let s500 = buffer500Hz.floatChannelData![0]

        for i in 0..<frames {
            s30[i] = 0.5 * sin(Float(2.0 * Double.pi * 30.0 * Double(i) / 16_000.0))
            s500[i] = 0.5 * sin(Float(2.0 * Double.pi * 500.0 * Double(i) / 16_000.0))
        }

        AudioPreprocessor.applyHighPassFilter(
            samples: s30, count: frames, sampleRate: 16_000, cutoff: 80.0)
        AudioPreprocessor.applyHighPassFilter(
            samples: s500, count: frames, sampleRate: 16_000, cutoff: 80.0)

        var peak30: Float = 0
        var peak500: Float = 0
        // Measure after filter settle (after frame 800)
        for i in 800..<frames {
            peak30 = max(peak30, abs(s30[i]))
            peak500 = max(peak500, abs(s500[i]))
        }

        // 30 Hz should be significantly attenuated compared to 500 Hz
        #expect(peak30 < 0.26)
        #expect(peak500 > 0.45) // 500 Hz passes through essentially unattenuated
        #expect(peak30 < peak500 * 0.55)
    }

    @Test("normalization elevates quiet speech toward target peak without exceeding ceiling")
    func normalizesQuietAudio() {
        let frames = 16_000
        let buffer = makeBuffer(frames: frames)
        let samples = buffer.floatChannelData![0]

        // Very quiet 400 Hz signal (peak 0.1)
        for i in 0..<frames {
            samples[i] = 0.1 * sin(Float(2.0 * Double.pi * 400.0 * Double(i) / 16_000.0))
        }

        AudioPreprocessor.processBuffer(buffer)

        var peak: Float = 0
        for i in 800..<frames {
            peak = max(peak, abs(samples[i]))
        }

        // Target peak is 0.85, max gain is 4.0x -> 0.1 * 4.0 = ~0.4 or higher
        #expect(peak >= 0.35)
        #expect(peak <= 0.9)
    }

    @Test("silence masking zeroes out background noise floor below silenceThreshold")
    func silenceMaskingZeroesOutNoiseFloor() {
        let frames = 16_000 // 1 second
        let buffer = makeBuffer(frames: frames)
        let samples = buffer.floatChannelData![0]

        // Low-amplitude hiss (below silenceThreshold = 0.005)
        for i in 0..<frames {
            samples[i] = 0.002 * ((Float(i % 100) / 50.0) - 1.0)
        }

        AudioPreprocessor.processBuffer(buffer, silenceThreshold: 0.005)

        var nonZeroCount = 0
        for i in 0..<frames {
            if abs(samples[i]) > 0.00001 {
                nonZeroCount += 1
            }
        }

        #expect(nonZeroCount == 0)
        #expect(buffer.frameLength == AVAudioFrameCount(frames))
    }

    @Test("silence masking keeps short quiet dips inside speech intact")
    func silenceMaskingKeepsShortDipsInsideSpeech() {
        let frames = 16_000  // 1 s: 400 ms tone, 100 ms near-silence, 500 ms tone
        let buffer = makeBuffer(frames: frames)
        let samples = buffer.floatChannelData![0]
        for i in 0..<frames {
            let inDip = (6_400..<8_000).contains(i)
            let amplitude: Float = inDip ? 0.001 : 0.3
            samples[i] = amplitude * sin(Float(2.0 * Double.pi * 400.0 * Double(i) / 16_000.0))
        }

        AudioPreprocessor.processBuffer(buffer, silenceThreshold: 0.005)

        // The 100 ms dip (5 windows) is shorter than the 300 ms minimum run, so it survives.
        var dipEnergy: Float = 0
        for i in 6_700..<7_700 { dipEnergy += abs(samples[i]) }
        #expect(dipEnergy > 0)
    }

    @Test("default silence masking preserves quiet distant speakers when a loud speaker caps normalization")
    func defaultSilenceMaskingPreservesQuietDistantSpeakers() {
        let frames = 16_000 * 2  // 2 s: 1 s loud speaker (0.9 peak), 1 s quiet distant speaker (0.0045 peak ≈ 0.0032 RMS)
        let buffer = makeBuffer(frames: frames)
        let samples = buffer.floatChannelData![0]
        for i in 0..<frames {
            let amplitude: Float = i < 16_000 ? 0.9 : 0.0045
            samples[i] = amplitude * sin(Float(2.0 * Double.pi * 400.0 * Double(i) / 16_000.0))
        }

        AudioPreprocessor.processBuffer(buffer)

        var quietPeak: Float = 0
        for i in 20_000..<28_000 {
            quietPeak = max(quietPeak, abs(samples[i]))
        }
        // Previously, 0.005 RMS silence masking wiped the entire quiet second to 0.0.
        #expect(quietPeak >= 0.003)
    }

    @Test("normalization still elevates quiet speech even when a single transient click hits 0.95")
    func normalizesQuietSpeechDespiteSingleTransientSpike() {
        let frames = 16_000 // 1 second (50 windows of 20 ms)
        let buffer = makeBuffer(frames: frames)
        let samples = buffer.floatChannelData![0]

        // Quiet 400 Hz speech tone (peak 0.1) across the whole second
        for i in 0..<frames {
            samples[i] = 0.1 * sin(Float(2.0 * Double.pi * 400.0 * Double(i) / 16_000.0))
        }
        // Inject a single transient click in one frame
        samples[4000] = 0.95

        AudioPreprocessor.processBuffer(buffer)

        // Measure speech level well away from the transient click
        var speechPeak: Float = 0
        for i in 8000..<12_000 {
            speechPeak = max(speechPeak, abs(samples[i]))
        }

        // Without percentile-based normalization, speechPeak would remain ~0.1.
        // With percentile-based normalization, it is boosted by 4x to ~0.4.
        #expect(speechPeak >= 0.35)
        // Transient is clamped to 1.0
        #expect(abs(samples[4000]) <= 1.0)
    }
}
