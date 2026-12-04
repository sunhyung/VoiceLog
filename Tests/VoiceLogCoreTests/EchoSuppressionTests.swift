import AVFoundation
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("EchoDetector & EchoSegmentFilter")
struct EchoSuppressionTests {

    /// Generates a speech-like amplitude-modulated 10 ms RMS envelope (alternating syllable bursts
    /// and brief pauses) so Pearson correlation has strong variance just like real human speech.
    private func speechEnvelope(blocks: Int, seed: UInt64, amplitude: Float = 0.20) -> [Float] {
        var state = seed
        func nextUnit() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float((state >> 33) & 0xFFFF) / Float(0xFFFF)
        }

        var env = [Float](repeating: 0, count: blocks)
        var i = 0
        while i < blocks {
            // Speech burst of 15–45 blocks (150–450 ms) with syllable-like modulation.
            let burst = 15 + Int(nextUnit() * 30)
            let burstAmp = amplitude * (0.4 + 0.6 * nextUnit())
            for j in 0..<burst where i + j < blocks {
                let phase = Float(j) / Float(max(1, burst))
                let shape = sin(phase * Float.pi)
                env[i + j] = burstAmp * (0.3 + 0.7 * shape)
            }
            i += burst
            // Pause of 8–25 blocks (80–250 ms).
            let pause = 8 + Int(nextUnit() * 17)
            i += pause
        }
        return env
    }

    /// Synthesizes a 16 kHz mono Float32 waveform matching a 10 ms RMS envelope.
    private func synthesizeWaveform(from envelope: [Float], frequency: Double = 320) -> [Float] {
        let blockFrames = 160  // 10 ms at 16 kHz
        var samples = [Float](repeating: 0, count: envelope.count * blockFrames)
        let peakScale = sqrt(Float(2))  // sine wave peak = sqrt(2) * RMS
        for b in 0..<envelope.count {
            let amp = envelope[b] * peakScale
            let base = b * blockFrames
            for k in 0..<blockFrames {
                let t = Double(base + k) / 16_000.0
                samples[base + k] = amp * sin(Float(2.0 * Double.pi * frequency * t))
            }
        }
        return samples
    }

    private func writeWAV(_ samples: [Float], to url: URL) throws {
        let buffer = AVAudioPCMBuffer(
            pcmFormat: CanonicalAudio.processingFormat,
            frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        buffer.floatChannelData![0].update(from: samples, count: samples.count)

        let file = try AVAudioFile(
            forWriting: url,
            settings: CanonicalAudio.fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        try file.write(from: buffer)
    }

    @Test("detects speakerphone echo at steady 50 ms room lag and measures leak gain accurately")
    func detectsSteadyNearEcho() {
        let blocks = 3_000  // 30 seconds
        let lagBlocks = 5   // 50 ms
        let leakGain: Float = 0.25

        let sysEnv = speechEnvelope(blocks: blocks, seed: 42, amplitude: 0.24)
        var micEnv = [Float](repeating: 0, count: blocks)
        for i in lagBlocks..<blocks {
            micEnv[i] = sysEnv[i - lagBlocks] * leakGain
        }

        let analysis = EchoDetector.analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
        #expect(analysis.isEchoPresent)
        #expect(analysis.offsetBlocks == 0)
        #expect(abs(analysis.primaryLag - lagBlocks) <= 1)
        #expect(abs(analysis.medianLeakGain - leakGain) < 0.03)
    }

    @Test("headphone recording with two independent speakers never triggers false echo")
    func headphoneRecordingHasNoEcho() {
        let blocks = 4_000  // 40 seconds
        let sysEnv = speechEnvelope(blocks: blocks, seed: 101, amplitude: 0.22)
        let micEnv = speechEnvelope(blocks: blocks, seed: 999, amplitude: 0.22)

        let analysis = EchoDetector.analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
        #expect(!analysis.isEchoPresent)
    }

    @Test("detects steady far track offset (800 ms) when tracks sit apart on meeting time")
    func detectsSteadyFarOffset() {
        let blocks = 4_500  // 45 seconds
        let offsetBlocks = 80  // 800 ms
        let leakGain: Float = 0.22

        let sysEnv = speechEnvelope(blocks: blocks, seed: 77, amplitude: 0.25)
        var micEnv = [Float](repeating: 0, count: blocks)
        for i in offsetBlocks..<blocks {
            micEnv[i] = sysEnv[i - offsetBlocks] * leakGain
        }

        let analysis = EchoDetector.analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
        #expect(analysis.isEchoPresent)
        #expect(abs(analysis.offsetBlocks - offsetBlocks) <= 1)
        #expect(abs(analysis.offsetSeconds - 0.8) <= 0.02)
    }

    @Test("span evaluation distinguishes pure echo from loud local user speech")
    func spanEvaluationDistinguishesPureEchoFromLocalSpeech() {
        let blocks = 3_000  // 30 seconds
        let lagBlocks = 4   // 40 ms
        let leakGain: Float = 0.20

        let sysEnv = speechEnvelope(blocks: blocks, seed: 1234, amplitude: 0.25)
        var micEnv = [Float](repeating: 0, count: blocks)
        for i in lagBlocks..<blocks {
            micEnv[i] = sysEnv[i - lagBlocks] * leakGain
        }
        // User speaks loudly between 20s and 24s (blocks 2000..2400).
        let userEnv = speechEnvelope(blocks: 400, seed: 5678, amplitude: 0.35)
        for i in 0..<400 {
            micEnv[2000 + i] += userEnv[i]
        }

        let analysis = EchoDetector.analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
        #expect(analysis.isEchoPresent)

        let echoSpan = analysis.evaluate(range: TimeRange(start: 4.0, end: 8.0))
        #expect(echoSpan?.correlated == true)
        #expect(echoSpan?.withinLeakLevel == true)
        #expect(echoSpan?.isPureEcho == true)

        let userSpan = analysis.evaluate(range: TimeRange(start: 20.0, end: 24.0))
        #expect(userSpan?.withinLeakLevel == false)
        #expect(userSpan?.isPureEcho == false)
    }

    @Test("pre-STT pure-echo masking zeroes echo while preserving user speech and exact duration")
    func pureEchoMaskingPreservesUserSpeechAndFrameCount() {
        let blocks = 2_400  // 24 seconds
        let lagBlocks = 4   // 40 ms
        let leakGain: Float = 0.22

        var sysEnv = speechEnvelope(blocks: blocks, seed: 31415, amplitude: 0.25)
        // Remote speaker is quiet between 12s and 16s so local user talks cleanly there.
        for b in 1200..<1600 { sysEnv[b] = 0 }

        var micEnv = [Float](repeating: 0, count: blocks)
        for b in lagBlocks..<blocks {
            micEnv[b] = sysEnv[b - lagBlocks] * leakGain
        }
        // Local user talks during remote pause (12s–16s) AND double-talks loudly (18s–20s).
        for b in 1250..<1550 { micEnv[b] = 0.30 }
        for b in 1800..<2000 { micEnv[b] += 0.35 }

        let sysSamples = synthesizeWaveform(from: sysEnv, frequency: 300)
        var micSamples = synthesizeWaveform(from: micEnv, frequency: 440)
        let originalCount = micSamples.count

        let analysis = EchoDetector.analyze(
            microphoneSamples: micSamples, systemSamples: sysSamples)
        #expect(analysis.isEchoPresent)

        let maskedBlocks = micSamples.withUnsafeMutableBufferPointer { ptr in
            EchoDetector.maskPureEcho(
                samples: ptr.baseAddress!,
                count: ptr.count,
                sampleRate: 16_000,
                analysis: analysis)
        }

        #expect(maskedBlocks > 200)
        #expect(micSamples.count == originalCount)

        // Pure echo region (2s–8s) should be heavily attenuated.
        let echoPeak = micSamples[(2 * 16_000)..<(8 * 16_000)].map(abs).max() ?? 0
        #expect(echoPeak < 0.01)

        // Local user speech during pause (13s–15s) must be completely untouched.
        let pauseSpeechPeak = micSamples[(13 * 16_000)..<(15 * 16_000)].map(abs).max() ?? 0
        #expect(pauseSpeechPeak > 0.35)

        // Loud local double-talk (18.5s–19.5s) must remain preserved.
        let doubleTalkPeak = micSamples[(18_500 * 16)..<(19_500 * 16)].map(abs).max() ?? 0
        #expect(doubleTalkPeak > 0.35)
    }

    @Test("file-based analyze and maskPureEcho preserve exact WAV frame count")
    func fileBasedMaskingPreservesFrameCount() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-echo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let blocks = 2_400
        let lagBlocks = 5
        let sysEnv = speechEnvelope(blocks: blocks, seed: 2026, amplitude: 0.25)
        var micEnv = [Float](repeating: 0, count: blocks)
        for b in lagBlocks..<blocks { micEnv[b] = sysEnv[b - lagBlocks] * 0.25 }

        let sysURL = dir.appendingPathComponent("system.wav")
        let micURL = dir.appendingPathComponent("mic.wav")
        let outURL = dir.appendingPathComponent("mic_masked.wav")

        try writeWAV(synthesizeWaveform(from: sysEnv), to: sysURL)
        try writeWAV(synthesizeWaveform(from: micEnv), to: micURL)

        let analysis = EchoDetector.analyze(microphoneURL: micURL, systemURL: sysURL)
        #expect(analysis.isEchoPresent)

        let masked = try EchoDetector.maskPureEcho(
            microphoneURL: micURL, analysis: analysis, outputURL: outURL)
        #expect(masked > 500)

        let origFile = try AVAudioFile(forReading: micURL)
        let outFile = try AVAudioFile(forReading: outURL)
        #expect(origFile.length == outFile.length)
        // Entire mic file was pure echo -> output should now be essentially silent.
        #expect(!AudioProbe.containsAudibleSound(outURL))
    }

    @Test("EchoSegmentFilter removes Korean echo despite spacing differences and protects replies")
    func koreanEchoFilterAndProtectedReplies() {
        let blocks = 3_000  // 30s
        let lagBlocks = 4
        let leakGain: Float = 0.22

        let sysEnv = speechEnvelope(blocks: blocks, seed: 8080, amplitude: 0.25)
        var micEnv = [Float](repeating: 0, count: blocks)
        for b in lagBlocks..<blocks { micEnv[b] = sysEnv[b - lagBlocks] * leakGain }
        // User speaks loudly from 18s–22s (real local speech overlapping remote).
        for b in 1800..<2200 { micEnv[b] += 0.40 }

        let analysis = EchoDetector.analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
        #expect(analysis.isEchoPresent)

        let systemSegments = [
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: 2.0, end: 6.0),
                text: "안녕하세요 오늘은 현대 오토에버에서 POC 웹사이트 데모를 진행하겠습니다",
                isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: 8.0, end: 11.0),
                text: "일정은 다음 주 금요일까지 마무리할 예정입니다",
                isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: 18.0, end: 22.0),
                text: "이 부분은 백엔드 API 스펙을 먼저 확정해야 합니다",
                isFinal: true),
        ]

        let echoKorean = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 2.05, end: 6.05),
            // Deliberately different spacing from system segment
            text: "안녕하세요 오늘은 현대오토에버에서 POC 웹 사이트 데모를 진행하겠습니다",
            isFinal: true)

        let protectedKoreanReply = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 9.0, end: 10.0),
            text: "네, 알겠습니다",
            isFinal: true)

        let readBackAfterTail = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 12.0, end: 15.0),  // > 0.5s after 11.0
            text: "일정은 다음 주 금요일까지 마무리할 예정입니다",
            isFinal: true)

        let loudLocalSpeech = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 18.2, end: 21.8),
            text: "이 부분은 백엔드 API 스펙을 먼저 확정해야 합니다",
            isFinal: true)

        let filtered = EchoSegmentFilter.filter(
            microphoneSegments: [
                echoKorean, protectedKoreanReply, readBackAfterTail, loudLocalSpeech,
            ],
            systemSegments: systemSegments,
            analysis: analysis)

        #expect(!filtered.contains(echoKorean))
        #expect(filtered.contains(protectedKoreanReply))
        #expect(filtered.contains(readBackAfterTail))
        #expect(filtered.contains(loudLocalSpeech))
    }

    @Test("EchoSegmentFilter is a complete no-op when no echo is detected (headphones)")
    func filterIsNoOpWithoutEcho() {
        let seg = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 1.0, end: 4.0),
            text: "We should finalize the pricing model this week",
            isFinal: true)
        let sys = TranscriptSegment(
            track: .system, speakerID: "system-1",
            range: TimeRange(start: 1.0, end: 4.0),
            text: "We should finalize the pricing model this week",
            isFinal: true)

        let filtered = EchoSegmentFilter.filter(
            microphoneSegments: [seg], systemSegments: [sys], analysis: .none)
        #expect(filtered == [seg])
    }

    @Test("EchoSegmentFilter catches an echoed English line straddling two system segments")
    func catchesJoinedEchoAcrossTwoSystemSegments() {
        let blocks = 3_000
        let lagBlocks = 3
        let sysEnv = speechEnvelope(blocks: blocks, seed: 555, amplitude: 0.25)
        var micEnv = [Float](repeating: 0, count: blocks)
        for b in lagBlocks..<blocks { micEnv[b] = sysEnv[b - lagBlocks] * 0.20 }

        let analysis = EchoDetector.analyze(microphoneEnvelope: micEnv, systemEnvelope: sysEnv)
        #expect(analysis.isEchoPresent)

        let sys = [
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: 4.0, end: 6.5),
                text: "First we need to review the architecture",
                isFinal: true),
            TranscriptSegment(
                track: .system, speakerID: "system-1",
                range: TimeRange(start: 6.6, end: 9.0),
                text: "and then deploy the updated pipeline tomorrow",
                isFinal: true),
        ]

        let micEcho = TranscriptSegment(
            track: .microphone, speakerID: Speaker.localUserID,
            range: TimeRange(start: 4.05, end: 9.05),
            text: "First we need to review the architecture and then deploy the updated pipeline tomorrow",
            isFinal: true)

        let filtered = EchoSegmentFilter.filter(
            microphoneSegments: [micEcho], systemSegments: sys, analysis: analysis)
        #expect(filtered.isEmpty)
    }
}
