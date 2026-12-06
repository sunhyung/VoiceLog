import AVFoundation
import Foundation

/// Extracts a compact normalized amplitude envelope from a saved audio track (`.wav` or `.m4a`)
/// so the mini player can draw a clickable speech waveform seek bar without holding full PCM
/// in memory.
public enum AudioWaveform {

    /// Reads `url` off the main thread and downsamples it into `binCount` normalized bars (`0…1`).
    ///
    /// Uses streaming chunk reads (16,384 frames at a time) so even multi-hour recordings stay
    /// light on memory and compute in tens of milliseconds.
    public static func samples(from url: URL, binCount: Int = 96) async -> [Float] {
        guard binCount > 0 else { return [] }
        return await Task.detached(priority: .userInitiated) {
            extractSamplesSync(from: url, binCount: binCount)
        }.value
    }

    /// Downsamples an in-memory Float32 mono signal into `binCount` perceptually scaled bars (`0…1`).
    public static func binSamples(_ samples: [Float], binCount: Int) -> [Float] {
        guard binCount > 0, !samples.isEmpty else { return [] }

        var rawBins = [Float](repeating: 0, count: binCount)
        let total = samples.count

        for bin in 0..<binCount {
            let start = bin * total / binCount
            let end = max(start + 1, (bin + 1) * total / binCount)
            let clampedEnd = min(end, total)
            guard start < clampedEnd else { continue }

            var sumSquares: Double = 0
            for idx in start..<clampedEnd {
                let s = Double(samples[idx])
                sumSquares += s * s
            }
            rawBins[bin] = Float(sqrt(sumSquares / Double(clampedEnd - start)))
        }

        return normalize(rawBins)
    }

    // MARK: - Private

    private static func extractSamplesSync(from url: URL, binCount: Int) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let totalFrames = Int(file.length)
        guard totalFrames > 0 else { return [] }

        let format = file.processingFormat
        let channelCount = Int(max(1, format.channelCount))
        let chunkFrames = 16_384
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(chunkFrames))
        else { return [] }

        var sumSquares = [Double](repeating: 0, count: binCount)
        var counts = [Int](repeating: 0, count: binCount)
        var frameCursor = 0

        while frameCursor < totalFrames {
            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: AVAudioFrameCount(chunkFrames))
            } catch {
                break
            }
            let readCount = Int(buffer.frameLength)
            guard readCount > 0, let channelData = buffer.floatChannelData else { break }

            let firstChannel = channelData[0]
            for i in 0..<readCount {
                let globalFrame = frameCursor + i
                let bin = min(binCount - 1, globalFrame * binCount / totalFrames)
                let sample: Double
                if channelCount == 1 {
                    sample = Double(firstChannel[i])
                } else {
                    var sum: Double = 0
                    for ch in 0..<channelCount {
                        sum += Double(channelData[ch][i])
                    }
                    sample = sum / Double(channelCount)
                }
                sumSquares[bin] += sample * sample
                counts[bin] += 1
            }

            frameCursor += readCount
        }

        var rawBins = [Float](repeating: 0, count: binCount)
        for bin in 0..<binCount where counts[bin] > 0 {
            rawBins[bin] = Float(sqrt(sumSquares[bin] / Double(counts[bin])))
        }
        return normalize(rawBins)
    }

    /// Scales RMS levels perceptually so speech stands out clearly from quiet room tone while
    /// keeping silent segments visibly low.
    private static func normalize(_ rawBins: [Float]) -> [Float] {
        let peak = rawBins.max() ?? 0
        guard peak > 1e-6 else {
            return [Float](repeating: 0.08, count: rawBins.count)
        }
        return rawBins.map { value in
            let ratio = max(0, min(1, value / peak))
            // Perceptual curve compresses loud spikes while preserving dynamic contrast.
            let curved = pow(ratio, 0.55)
            return max(0.08, min(1.0, curved))
        }
    }
}
