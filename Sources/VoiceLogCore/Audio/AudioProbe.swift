import AVFoundation
import Foundation

/// Cheap inspection of a recorded track before the expensive models get near it.
///
/// An in-person meeting still records a system-audio track, and that track is digital silence
/// because nothing is playing through the Mac. Handing it to Whisper costs roughly 1.4x the
/// recording's duration to produce nothing at all — around 85 minutes of wasted compute on a
/// one-hour meeting. Reading the samples takes well under a second, so it is always worth
/// asking whether there is anything there first.
public enum AudioProbe {

    /// Peak absolute sample value, 0…1. Zero for a file with no frames.
    public static func peakAmplitude(of fileURL: URL) throws -> Float {
        let file = try AVAudioFile(forReading: fileURL)
        guard file.length > 0 else { return 0 }

        let format = file.processingFormat
        // Read in blocks so a long recording never has to be resident all at once.
        let blockFrames: AVAudioFrameCount = 1 << 16
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockFrames) else {
            return 0
        }

        var peak: Float = 0
        while file.framePosition < file.length {
            try file.read(into: buffer)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(format.channelCount) {
                let samples = channels[channel]
                for index in 0..<frames {
                    peak = max(peak, abs(samples[index]))
                }
            }
        }
        return peak
    }

    /// Length of the track in seconds, or `nil` when the file cannot be read.
    ///
    /// Reads the header only — no samples — so it is cheap enough to ask before deciding
    /// whether handing a file to a recogniser is worth doing at all.
    public static func duration(of fileURL: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: fileURL) else { return nil }
        let rate = file.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }

    /// Below this, a track holds nothing a speech model could use.
    ///
    /// Roughly -46 dBFS. Well under the level of even a distant voice on a laptop microphone,
    /// but above the dither and DC offset a "silent" capture can still carry, so a genuinely
    /// quiet-but-real recording is never discarded.
    public static let silenceThreshold: Float = 0.005

    /// Whether the track is worth transcribing at all.
    ///
    /// Returns `true` when the level cannot be measured: refusing to process a track is a
    /// worse failure than spending time on one that turns out to be empty.
    public static func containsAudibleSound(_ fileURL: URL) -> Bool {
        guard let peak = try? peakAmplitude(of: fileURL) else { return true }
        return peak >= silenceThreshold
    }
}
