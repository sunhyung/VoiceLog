import AVFoundation
import Foundation
import Testing

@testable import VoiceLogCore

@Suite("AudioCompressor")
struct AudioCompressorTests {

    private func writeToneWAV(durationSeconds: Double, to url: URL) throws {
        let frames = Int(durationSeconds * CanonicalAudio.sampleRate)
        let buffer = AVAudioPCMBuffer(
            pcmFormat: CanonicalAudio.processingFormat,
            frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let dst = buffer.floatChannelData![0]
        for i in 0..<frames {
            dst[i] = 0.25 * sin(Float(2.0 * Double.pi * 440.0 * Double(i) / CanonicalAudio.sampleRate))
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: CanonicalAudio.fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        try file.write(from: buffer)
    }

    @Test("compressToM4A shrinks a 16 kHz WAV dramatically while keeping it readable and preserving duration")
    func compressesWAVToM4A() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-compress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wavURL = dir.appendingPathComponent("mic.wav")
        let m4aURL = dir.appendingPathComponent("mic.m4a")
        try writeToneWAV(durationSeconds: 3.0, to: wavURL)

        try await AudioCompressor.compressToM4A(sourceURL: wavURL, destinationURL: m4aURL)

        let wavBytes = (try FileManager.default.attributesOfItem(atPath: wavURL.path)[.size] as? Int) ?? 0
        let m4aBytes = (try FileManager.default.attributesOfItem(atPath: m4aURL.path)[.size] as? Int) ?? 0
        #expect(wavBytes > 90_000)
        #expect(m4aBytes > 1_000)
        #expect(m4aBytes < wavBytes / 3)

        let readable = try AVAudioFile(forReading: m4aURL)
        let m4aDuration = Double(readable.length) / readable.processingFormat.sampleRate
        #expect(abs(m4aDuration - 3.0) < 0.2)
    }

    @Test("compressTracks updates meta.json to .m4a filenames and removes original WAVs safely")
    func compressesRecordingTracksInStore() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog-compress-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecordingStore(rootDirectory: dir)
        let id = UUID()
        let recDir = try await store.makeRecordingDirectory(id: id)
        let micWAV = recDir.appendingPathComponent("mic.wav")
        let sysWAV = recDir.appendingPathComponent("system.wav")
        try writeToneWAV(durationSeconds: 2.0, to: micWAV)
        try writeToneWAV(durationSeconds: 2.0, to: sysWAV)

        let recording = Recording(
            id: id,
            title: "Compression Test",
            duration: 2.0,
            localeIdentifier: "ko-KR",
            microphoneTrackFilename: "mic.wav",
            systemTrackFilename: "system.wav")
        try await store.save(recording)

        let compressed = await AudioCompressor.compressTracks(for: recording, in: store)
        #expect(compressed.microphoneTrackFilename == "mic.m4a")
        #expect(compressed.systemTrackFilename == "system.m4a")

        let reloaded = try await store.load(id: id)
        #expect(reloaded.microphoneTrackFilename == "mic.m4a")
        #expect(reloaded.systemTrackFilename == "system.m4a")
        #expect(!FileManager.default.fileExists(atPath: micWAV.path))
        #expect(!FileManager.default.fileExists(atPath: sysWAV.path))
        #expect(FileManager.default.fileExists(atPath: recDir.appendingPathComponent("mic.m4a").path))
        #expect(FileManager.default.fileExists(atPath: recDir.appendingPathComponent("system.m4a").path))
    }
}
