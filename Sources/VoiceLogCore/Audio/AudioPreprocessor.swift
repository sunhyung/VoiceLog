import AVFoundation
import Foundation
import OSLog

/// Non-destructive audio conditioning for speech recognition and diarization models.
///
/// Models like Whisper and pyannote are sensitive to low-frequency desk/AC rumble, quiet voices,
/// and background microphone hiss during pauses. At the same time, VoiceLog's sacred invariant is
/// `file time == session time`: trimming audio duration or cutting silent spans would break the
/// timestamp alignment between the microphone track and the system track, and desynchronize
/// diarizer speaker attribution.
///
/// This preprocessor conditions audio **in place** while preserving the exact duration, sample rate,
/// and frame count:
/// 1. **High-pass filter (80 Hz 2nd-order Biquad)**: Strips sub-speech rumble, mains hum, and mechanical clicks.
/// 2. **Peak / Loudness Normalization**: Elevates quiet voices toward a target peak (-1.5 dBFS ≈ 0.85)
///    with a safety gain ceiling so soft speech is not lost.
/// 3. **Non-destructive Silence Masking**: Evaluates 20 ms RMS windows against a silence floor
///    and zeroes out noise floor during pauses, eliminating Whisper hallucination loops without
///    dropping a single millisecond.
public enum AudioPreprocessor {

    private static let log = Logger(subsystem: "app.voicelog", category: "AudioPreprocessor")

    /// Target peak level (roughly -1.5 dBFS).
    public static let targetPeak: Float = 0.85

    /// Maximum gain multiplier applied during normalization (+12 dB).
    public static let maxGain: Float = 4.0

    /// High-pass filter cutoff frequency in Hz.
    public static let highPassCutoff: Double = 80.0

    /// Window duration for RMS calculation (20 ms).
    public static let vadWindowSeconds: Double = 0.02

    /// Crossfade ramp duration at silence mask boundaries (4 ms) to prevent step discontinuities.
    public static let silenceRampSeconds: Double = 0.004

    /// Shortest run of quiet windows that is masked (15 × 20 ms = 300 ms).
    public static let minSilentRunWindows = 15

    /// RMS silence-masking threshold (~-56.5 dBFS RMS).
    ///
    /// Kept well below ``AudioProbe/silenceThreshold`` (`0.005`, which is a *peak* amplitude
    /// floor): conversational speech has a 12–15 dB crest factor, so a distant speaker in an
    /// in-person room whose peaks reach 0.015–0.025 sits around 0.002–0.004 RMS and would be
    /// erased by a 0.005 RMS gate whenever a closer speaker caps normalization gain.
    public static let defaultSilenceRMSThreshold: Float = 0.0015

    public enum PreprocessorError: Error, LocalizedError {
        case bufferAllocationFailed

        public var errorDescription: String? {
            switch self {
            case .bufferAllocationFailed:
                return L10n.tr("오디오 전처리 버퍼를 할당하지 못했습니다.")
            }
        }
    }

    /// Processes an existing 16 kHz mono WAV file into a conditioned output WAV file.
    /// The output duration and frame count match the input exactly.
    @discardableResult
    public static func processFile(
        at inputURL: URL,
        outputURL: URL,
        silenceThreshold: Float = defaultSilenceRMSThreshold
    ) throws -> URL {
        let inputFile = try AVAudioFile(forReading: inputURL)
        let format = inputFile.processingFormat
        let frameCount = AVAudioFrameCount(inputFile.length)
        guard frameCount > 0 else {
            // Empty file: copy directly
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            try FileManager.default.copyItem(at: inputURL, to: outputURL)
            return outputURL
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw PreprocessorError.bufferAllocationFailed
        }
        try inputFile.read(into: buffer)

        // Process in-memory
        processBuffer(buffer, sampleRate: format.sampleRate, silenceThreshold: silenceThreshold)

        // Write output WAV file using CanonicalAudio settings
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        let outputFile = try AVAudioFile(
            forWriting: outputURL,
            settings: CanonicalAudio.fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        try outputFile.write(from: buffer)

        log.info("Conditioned audio \(inputURL.lastPathComponent) -> \(outputURL.lastPathComponent) (\(buffer.frameLength) frames).")
        return outputURL
    }

    /// Conditions the Float32 samples in-place.
    public static func processBuffer(
        _ buffer: AVAudioPCMBuffer,
        sampleRate: Double = CanonicalAudio.sampleRate,
        silenceThreshold: Float = defaultSilenceRMSThreshold
    ) {
        guard let channelData = buffer.floatChannelData else { return }
        let channelCount = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        guard frames > 0, channelCount > 0 else { return }

        for ch in 0..<channelCount {
            let samples = channelData[ch]

            // 1. High-pass filter (80 Hz Butterworth biquad)
            applyHighPassFilter(samples: samples, count: frames, sampleRate: sampleRate, cutoff: highPassCutoff)

            // 2. Normalization
            applyNormalization(samples: samples, count: frames, targetPeak: targetPeak, maxGain: maxGain)

            // 3. Non-destructive silence masking
            applySilenceMasking(
                samples: samples,
                count: frames,
                sampleRate: sampleRate,
                windowSeconds: vadWindowSeconds,
                threshold: silenceThreshold)
        }
    }

    // MARK: - DSP Steps

    /// 2nd-order Butterworth High-Pass filter
    static func applyHighPassFilter(
        samples: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double,
        cutoff: Double
    ) {
        guard count > 0, sampleRate > 0, cutoff > 0 else { return }

        let omega = Double.pi * cutoff / sampleRate
        let cosOmega = cos(omega)
        let sinOmega = sin(omega)
        let alpha = sinOmega / (2.0 * (1.0 / sqrt(2.0)))

        let b0 = Float((1.0 + cosOmega) / 2.0)
        let b1 = Float(-(1.0 + cosOmega))
        let b2 = Float((1.0 + cosOmega) / 2.0)
        let a0 = Float(1.0 + alpha)
        let a1 = Float(-2.0 * cosOmega)
        let a2 = Float(1.0 - alpha)

        let nb0 = b0 / a0
        let nb1 = b1 / a0
        let nb2 = b2 / a0
        let na1 = a1 / a0
        let na2 = a2 / a0

        var x1: Float = 0
        var x2: Float = 0
        var y1: Float = 0
        var y2: Float = 0

        for i in 0..<count {
            let x0 = samples[i]
            let y0 = nb0 * x0 + nb1 * x1 + nb2 * x2 - na1 * y1 - na2 * y2
            x2 = x1
            x1 = x0
            y2 = y1
            y1 = y0
            samples[i] = y0
        }
    }

    /// Window-peak normalization with maximum gain clamp, resilient to isolated transient clicks.
    ///
    /// Instead of taking the single loudest sample in the file — where one microphone tap or
    /// desk bump at 0.90 would defeat normalization for an entire hour of quiet speech — we
    /// inspect 20 ms window peaks and use the 99th-percentile active window peak (falling back
    /// to the maximum window peak on very short clips), then soft-clamp any transient samples
    /// that exceed ` [-1.0, 1.0] `.
    private static func applyNormalization(
        samples: UnsafeMutablePointer<Float>,
        count: Int,
        targetPeak: Float,
        maxGain: Float
    ) {
        guard count > 0 else { return }

        let windowSize = 320 // 20 ms at 16 kHz
        var windowPeaks: [Float] = []
        windowPeaks.reserveCapacity((count + windowSize - 1) / windowSize)

        var globalPeak: Float = 0
        var offset = 0
        while offset < count {
            let len = min(windowSize, count - offset)
            var wPeak: Float = 0
            for i in 0..<len {
                let a = abs(samples[offset + i])
                if a > wPeak { wPeak = a }
            }
            if wPeak > globalPeak { globalPeak = wPeak }
            if wPeak > 0.0001 {
                windowPeaks.append(wPeak)
            }
            offset += len
        }

        guard globalPeak > 0.0001, !windowPeaks.isEmpty else { return }

        let referencePeak: Float
        if windowPeaks.count >= 20 {
            windowPeaks.sort()
            // 95th percentile of active windows ignores isolated 1-window transient spikes
            let idx = min(windowPeaks.count - 1, Int(Double(windowPeaks.count - 1) * 0.95))
            referencePeak = windowPeaks[idx]
        } else {
            referencePeak = globalPeak
        }

        guard referencePeak > 0.0001, referencePeak < targetPeak else { return }
        let gain = min(targetPeak / referencePeak, maxGain)

        for i in 0..<count {
            let amplified = samples[i] * gain
            // Soft-clip transients exceeding targetPeak while keeping normal speech linear
            if abs(amplified) > 1.0 {
                samples[i] = amplified > 0 ? 1.0 : -1.0
            } else {
                samples[i] = amplified
            }
        }
    }

    /// Zeroes out frames in windows where RMS falls below threshold, preventing hallucination,
    /// while applying a short linear ramp at active/silent transitions to avoid clicks.
    private static func applySilenceMasking(
        samples: UnsafeMutablePointer<Float>,
        count: Int,
        sampleRate: Double,
        windowSeconds: Double,
        threshold: Float
    ) {
        let windowSize = max(1, Int(sampleRate * windowSeconds))
        let numWindows = (count + windowSize - 1) / windowSize
        guard numWindows > 0 else { return }

        var isSilent = [Bool](repeating: false, count: numWindows)
        for w in 0..<numWindows {
            let offset = w * windowSize
            let currentWindow = min(windowSize, count - offset)
            var sumSquared: Float = 0
            for i in 0..<currentWindow {
                let s = samples[offset + i]
                sumSquared += s * s
            }
            let rms = sqrt(sumSquared / Float(currentWindow))
            isSilent[w] = (rms < threshold)
        }

        // Only sustained silence is masked. Single quiet 20 ms windows occur *inside* speech —
        // stop closures, unvoiced consonants, a distant speaker's softer syllables — and zeroing
        // those chops words into fragments that Whisper then skips or mis-hears. Requiring a run
        // of `minSilentRunWindows` keeps every syllable intact while still blanking real pauses,
        // which is what suppresses hallucination.
        var runStart = 0
        while runStart < numWindows {
            guard isSilent[runStart] else {
                runStart += 1
                continue
            }
            var runEnd = runStart
            while runEnd < numWindows && isSilent[runEnd] { runEnd += 1 }
            if runEnd - runStart < minSilentRunWindows {
                for w in runStart..<runEnd { isSilent[w] = false }
            }
            runStart = runEnd
        }

        let rampFrames = max(1, min(windowSize / 2, Int(sampleRate * silenceRampSeconds)))

        for w in 0..<numWindows {
            let offset = w * windowSize
            let currentWindow = min(windowSize, count - offset)

            if isSilent[w] {
                let prevActive = (w > 0 && !isSilent[w - 1])
                let nextActive = (w + 1 < numWindows && !isSilent[w + 1])

                for i in 0..<currentWindow {
                    var factor: Float = 0
                    if prevActive && i < rampFrames {
                        // Fade out from previous active window
                        factor = max(factor, 1.0 - Float(i + 1) / Float(rampFrames))
                    }
                    if nextActive && i >= currentWindow - rampFrames {
                        // Fade in toward next active window
                        let distFromEnd = currentWindow - i
                        factor = max(factor, 1.0 - Float(distFromEnd) / Float(rampFrames))
                    }
                    samples[offset + i] *= factor
                }
            }
        }
    }
}
