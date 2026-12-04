import AVFoundation
import CoreAudio
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("SystemAudioCapture & TrackWriter")
struct SystemAudioCaptureTests {

    @Test("extractMonoBuffer downmixes interleaved stereo Float32 tap buffers accurately")
    func extractMonoBufferInterleavedStereo() {
        let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

        // 4 frames of interleaved stereo: (0.2, 0.6), (-0.4, 0.4), (1.0, 0.0), (0.5, 0.5)
        var stereoSamples: [Float] = [0.2, 0.6, -0.4, 0.4, 1.0, 0.0, 0.5, 0.5]
        let out: AVAudioPCMBuffer? = stereoSamples.withUnsafeMutableBytes { rawBuf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(rawBuf.count),
                    mData: rawBuf.baseAddress))
            return withUnsafePointer(to: &abl) { ptr in
                SystemAudioCapture.extractMonoBuffer(
                    from: ptr,
                    tapChannels: 2,
                    isInterleaved: true,
                    isFloat: true,
                    monoFormat: monoFormat)
            }
        }

        #expect(out != nil)
        #expect(out?.frameLength == 4)
        let ch = out!.floatChannelData![0]
        #expect(abs(ch[0] - 0.4) < 1e-5)
        #expect(abs(ch[1] - 0.0) < 1e-5)
        #expect(abs(ch[2] - 0.5) < 1e-5)
        #expect(abs(ch[3] - 0.5) < 1e-5)
    }

    @Test("extractMonoBuffer handles non-interleaved stereo tap buffers")
    func extractMonoBufferNonInterleavedStereo() {
        let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!

        var left: [Float] = [0.2, 0.8, -0.2]
        var right: [Float] = [0.6, 0.2, -0.6]

        let out: AVAudioPCMBuffer? = left.withUnsafeMutableBytes { lBuf in
            right.withUnsafeMutableBytes { rBuf in
                let listPtr = AudioBufferList.allocate(maximumBuffers: 2)
                defer { free(listPtr.unsafeMutablePointer) }
                listPtr[0] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(lBuf.count), mData: lBuf.baseAddress)
                listPtr[1] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(rBuf.count), mData: rBuf.baseAddress)
                return SystemAudioCapture.extractMonoBuffer(
                    from: UnsafePointer(listPtr.unsafeMutablePointer),
                    tapChannels: 2,
                    isInterleaved: false,
                    isFloat: true,
                    monoFormat: monoFormat)
            }
        }

        #expect(out != nil)
        #expect(out?.frameLength == 3)
        let ch = out!.floatChannelData![0]
        #expect(abs(ch[0] - 0.4) < 1e-5)
        #expect(abs(ch[1] - 0.5) < 1e-5)
        #expect(abs(ch[2] - (-0.4)) < 1e-5)
    }

    @Test("TrackWriter pads mid-session device-rebuild gaps with silence to preserve file time == session time")
    func trackWriterPadsMidSessionGap() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-trackwriter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("system.wav")
        let writer = TrackWriter(url: url, label: "test-system")

        // Helper to make a 0.5s buffer at 16 kHz mono filled with 0.25.
        func makeChunk() -> AVAudioPCMBuffer {
            let frames = AVAudioFrameCount(8_000)  // 0.5s
            let buf = AVAudioPCMBuffer(
                pcmFormat: CanonicalAudio.processingFormat, frameCapacity: frames)!
            buf.frameLength = frames
            let dst = buf.floatChannelData![0]
            for i in 0..<Int(frames) { dst[i] = 0.25 }
            return buf
        }

        // First buffer at t = 0.2s (0.2s leading silence + 0.5s audio -> ends at 0.7s).
        writer.append(makeChunk(), atSessionTime: 0.2)
        // Normal contiguous buffer at t = 0.72s (0.02s jitter < 0.25s threshold -> no extra pad -> ends at 1.2s).
        writer.append(makeChunk(), atSessionTime: 0.72)
        // Simulated Bluetooth HFP tap rebuild gap: next buffer arrives at t = 2.0s (0.8s gap -> padded -> ends at 2.5s).
        writer.append(makeChunk(), atSessionTime: 2.0)

        let duration = try writer.finish()
        #expect(abs(duration - 2.5) < 0.02)

        // Verify the padded gap region (1.3s..1.9s) is silent while the rebuilt chunk (2.1s..2.4s) is audible.
        let file = try AVAudioFile(forReading: url)
        let buf = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buf)
        let samples = buf.floatChannelData![0]

        var gapPeak: Float = 0
        for i in Int(1.3 * 16_000)..<Int(1.9 * 16_000) {
            gapPeak = max(gapPeak, abs(samples[i]))
        }
        #expect(gapPeak < 0.001)

        var afterGapPeak: Float = 0
        for i in Int(2.1 * 16_000)..<Int(2.4 * 16_000) {
            afterGapPeak = max(afterGapPeak, abs(samples[i]))
        }
        #expect(afterGapPeak > 0.2)
    }

    @Test("TrackWriter accepts interleaved stereo buffers via deepCopy without dropping them")
    func trackWriterHandlesInterleavedStereo() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-interleaved-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("interleaved.wav")
        let writer = TrackWriter(url: url, label: "interleaved")

        let stereoInterleaved = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: true)!
        let frames: AVAudioFrameCount = 1_600  // 0.1s
        let buf = AVAudioPCMBuffer(pcmFormat: stereoInterleaved, frameCapacity: frames)!
        buf.frameLength = frames
        let abl = UnsafeMutableAudioBufferListPointer(buf.mutableAudioBufferList)
        let ptr = abl[0].mData!.assumingMemoryBound(to: Float.self)
        for i in 0..<Int(frames) {
            ptr[i * 2] = 0.4
            ptr[i * 2 + 1] = 0.4
        }

        writer.append(buf, atSessionTime: 0)
        let duration = try writer.finish()
        #expect(duration >= 0.09)
        #expect(AudioProbe.containsAudibleSound(url))
    }
}
