import AVFoundation
import Foundation
import Testing

@testable import VoiceLogCore

/// Writes a throwaway 16 kHz mono WAV in the system temp directory and deletes it afterwards.
private final class TemporaryWAV {
    let url: URL

    /// - Parameter fill: Sample magnitude written to every frame, 0…1.
    init(seconds: Double, fill: Float) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioProbeTests-\(UUID().uuidString).wav")

        var file: AVAudioFile? = try AVAudioFile(
            forWriting: url, settings: CanonicalAudio.fileSettings)
        guard let handle = file else { return }

        let frames = AVAudioFrameCount(seconds * CanonicalAudio.sampleRate)
        guard frames > 0,
            let buffer = AVAudioPCMBuffer(pcmFormat: handle.processingFormat, frameCapacity: frames)
        else { return }
        buffer.frameLength = frames

        if fill != 0, let channel = buffer.floatChannelData?[0] {
            // Alternating sign so the waveform has real peaks rather than a DC offset.
            for index in 0..<Int(frames) {
                channel[index] = index.isMultiple(of: 2) ? fill : -fill
            }
        }
        try handle.write(from: buffer)
        file = nil  // flushes the WAV header
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

@Suite("AudioProbe")
struct AudioProbeTests {

    @Test("digital silence measures as zero peak")
    func silenceIsZero() throws {
        let wav = try TemporaryWAV(seconds: 0.5, fill: 0)
        #expect(try AudioProbe.peakAmplitude(of: wav.url) == 0)
    }

    @Test("a loud track measures close to its fill level")
    func loudTrackPeak() throws {
        let wav = try TemporaryWAV(seconds: 0.5, fill: 0.5)
        let peak = try AudioProbe.peakAmplitude(of: wav.url)
        // 16-bit quantisation moves the value slightly.
        #expect(abs(peak - 0.5) < 0.01)
    }

    @Test("a silent track is not worth transcribing")
    func silenceIsSkipped() throws {
        let wav = try TemporaryWAV(seconds: 0.5, fill: 0)
        #expect(!AudioProbe.containsAudibleSound(wav.url))
    }

    @Test("an audible track is transcribed")
    func audibleTrackIsKept() throws {
        let wav = try TemporaryWAV(seconds: 0.5, fill: 0.2)
        #expect(AudioProbe.containsAudibleSound(wav.url))
    }

    @Test("a quiet but real recording is kept, not mistaken for silence")
    func quietSpeechIsKept() throws {
        // Comfortably above the threshold but far below normal speech level.
        let wav = try TemporaryWAV(seconds: 0.5, fill: 0.02)
        #expect(AudioProbe.containsAudibleSound(wav.url))
    }

    @Test("a track below the threshold is treated as silence")
    func nearSilenceIsSkipped() throws {
        let wav = try TemporaryWAV(seconds: 0.5, fill: 0.001)
        #expect(!AudioProbe.containsAudibleSound(wav.url))
    }

    @Test("an unreadable file is kept rather than silently dropped")
    func unreadableFileIsKept() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString).wav")
        #expect(AudioProbe.containsAudibleSound(missing))
    }
}
