import AVFoundation
import Foundation
import Testing
@testable import VoiceLogCore

@Suite("AudioWaveform")
struct AudioWaveformTests {

    @Test("binSamples distinguishes silence from speech and handles edge cases")
    func inMemoryBinning() {
        #expect(AudioWaveform.binSamples([], binCount: 10).isEmpty)
        #expect(AudioWaveform.binSamples([0.1, 0.2], binCount: 0).isEmpty)

        // All silence stays at the minimum visual floor.
        let silent = AudioWaveform.binSamples([Float](repeating: 0, count: 1600), binCount: 8)
        #expect(silent.count == 8)
        #expect(silent.allSatisfy { $0 <= 0.1 })

        // First half silent, second half strong sine wave.
        var signal = [Float](repeating: 0, count: 3200)
        for i in 1600..<3200 {
            signal[i] = 0.6 * sin(Float(i) * 0.1)
        }
        let bins = AudioWaveform.binSamples(signal, binCount: 8)
        #expect(bins.count == 8)
        let firstHalfMax = bins[0..<4].max() ?? 0
        let secondHalfMin = bins[4..<8].min() ?? 0
        #expect(firstHalfMax < 0.15)
        #expect(secondHalfMin > 0.85)
    }

    @Test("samples(from:) extracts accurate waveform bins from both WAV and compressed M4A files")
    func fileExtractionWavAndM4A() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-waveform-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("clip.wav")
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let totalFrames = 32_000 // 2 seconds
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames))!
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        let ptr = buffer.floatChannelData![0]
        // First second silent, second second 440 Hz tone.
        for i in 0..<totalFrames {
            ptr[i] = i < 16_000 ? 0 : 0.5 * sin(2 * .pi * 440 * Float(i) / 16_000)
        }
        do {
            let file = try AVAudioFile(
                forWriting: wavURL,
                settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 16_000,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false,
                ],
                commonFormat: .pcmFormatFloat32,
                interleaved: false)
            try file.write(from: buffer)
        }

        let wavBins = await AudioWaveform.samples(from: wavURL, binCount: 20)
        try #require(wavBins.count == 20)
        #expect((wavBins[0..<8].max() ?? 1) < 0.2)
        #expect((wavBins[12..<20].min() ?? 0) > 0.8)

        let m4aURL = dir.appendingPathComponent("clip.m4a")
        try await AudioCompressor.compressToM4A(sourceURL: wavURL, destinationURL: m4aURL)

        let m4aBins = await AudioWaveform.samples(from: m4aURL, binCount: 20)
        try #require(m4aBins.count == 20)
        #expect((m4aBins[0..<8].max() ?? 1) < 0.25)
        #expect((m4aBins[12..<20].min() ?? 0) > 0.75)
    }
}
