// AVFAudio's conversion and tap callbacks are declared `@Sendable` but are invoked
// synchronously on the caller's thread, so Swift 6 flags captures that are in fact safe.
@preconcurrency import AVFoundation
import Foundation
import OSLog

/// The one audio format everything downstream agrees on.
///
/// 16 kHz mono is the native input rate for both Apple's on-device speech models and
/// FluidAudio's pyannote/WeSpeaker bundles, so capturing straight to it means no consumer
/// ever has to resample — and the file on disk is sample-for-sample what the models see.
public enum CanonicalAudio {
    public static let sampleRate: Double = 16_000
    public static let channelCount: AVAudioChannelCount = 1

    /// Float32, non-interleaved — the in-memory format used between capture and the models.
    public static let processingFormat: AVAudioFormat = {
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: channelCount,
                interleaved: false)
        else {
            preconditionFailure("16 kHz mono Float32 is always representable")
        }
        return format
    }()

    /// 16-bit signed PCM — the on-disk format. Half the size of Float32 with no audible
    /// loss for speech, and playable by anything.
    ///
    /// Computed rather than stored: `[String: Any]` is not `Sendable`, so a stored static
    /// would be shared mutable state. Each caller gets its own dictionary.
    public static var fileSettings: [String: Any] {[
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channelCount,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]}
}

/// Resamples incoming capture buffers to ``CanonicalAudio`` and appends them to a WAV file.
///
/// Audio arrives on real-time-ish callback threads, so every buffer is copied and handed to a
/// private serial queue; nothing blocks the capture thread and writes stay strictly ordered.
///
/// The two tracks of a meeting rarely start at the same instant — ScreenCaptureKit takes
/// longer to spin up than `AVAudioEngine`. `append(_:atSessionTime:)` pads the head of the
/// file with silence for the first buffer's offset, which keeps *file time == session time*
/// for every track. That invariant is what lets diarization timings (computed from the file)
/// be compared directly against transcript timings from the other track.
public final class TrackWriter: @unchecked Sendable {

    public enum WriterError: Error, LocalizedError {
        case converterUnavailable(from: AVAudioFormat)
        case bufferAllocationFailed

        public var errorDescription: String? {
            switch self {
            case .converterUnavailable(let format):
                return "Cannot convert \(format) to 16 kHz mono."
            case .bufferAllocationFailed:
                return "Could not allocate an audio conversion buffer."
            }
        }
    }

    public let url: URL

    private let queue: DispatchQueue
    private let log = Logger(subsystem: "app.voicelog", category: "TrackWriter")

    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private var didWriteFirstBuffer = false
    private var framesWritten: AVAudioFramePosition = 0
    private var failure: Error?

    public init(url: URL, label: String) {
        self.url = url
        self.queue = DispatchQueue(label: "app.voicelog.trackwriter.\(label)", qos: .userInitiated)
    }

    /// Frames committed to disk so far. Divide by ``CanonicalAudio/sampleRate`` for seconds.
    public var framesWrittenSnapshot: AVAudioFramePosition {
        queue.sync { framesWritten }
    }

    /// Queues `buffer` for conversion and writing.
    ///
    /// - Parameter sessionTime: When this buffer starts, in seconds since the capture session
    ///   began. Only the first call's value is used, to size the leading silence.
    public func append(_ buffer: AVAudioPCMBuffer, atSessionTime sessionTime: TimeInterval) {
        guard let copy = buffer.deepCopy() else {
            log.error("Dropped a capture buffer: could not copy it off the callback thread.")
            return
        }
        queue.async { [self] in
            guard failure == nil else { return }
            do {
                try write(copy, sessionTime: sessionTime)
            } catch {
                failure = error
                log.error(
                    "Track \(self.url.lastPathComponent) failed: \(error.localizedDescription)")
            }
        }
    }

    /// Flushes pending writes and closes the file.
    /// - Returns: The recorded duration in seconds.
    @discardableResult
    public func finish() throws -> TimeInterval {
        try queue.sync {
            if let failure { throw failure }
            file = nil  // AVAudioFile finalizes the WAV header on deinit.
            return Double(framesWritten) / CanonicalAudio.sampleRate
        }
    }

    // MARK: - Serial queue only

    private func write(_ buffer: AVAudioPCMBuffer, sessionTime: TimeInterval) throws {
        let file = try openFile()

        if !didWriteFirstBuffer {
            didWriteFirstBuffer = true
            let leadingSilence = max(0, sessionTime)
            if leadingSilence > 0 {
                try writeSilence(seconds: leadingSilence, to: file)
            }
        }

        guard let converted = try convert(buffer), converted.frameLength > 0 else { return }
        try file.write(from: converted)
        framesWritten += AVAudioFramePosition(converted.frameLength)
    }

    private func openFile() throws -> AVAudioFile {
        if let file { return file }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = try AVAudioFile(forWriting: url, settings: CanonicalAudio.fileSettings)
        self.file = file
        return file
    }

    private func writeSilence(seconds: TimeInterval, to file: AVAudioFile) throws {
        let frames = AVAudioFrameCount(seconds * CanonicalAudio.sampleRate)
        guard frames > 0,
            let silence = AVAudioPCMBuffer(
                pcmFormat: CanonicalAudio.processingFormat, frameCapacity: frames)
        else { return }
        silence.frameLength = frames
        // A freshly allocated buffer is already zeroed, which is exactly silence.
        try file.write(from: silence)
        framesWritten += AVAudioFramePosition(frames)
    }

    private func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        if buffer.format == CanonicalAudio.processingFormat { return buffer }

        let converter = try reusableConverter(for: buffer.format)
        let ratio = CanonicalAudio.sampleRate / buffer.format.sampleRate
        // Extra headroom: resamplers emit a variable number of frames per call.
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard
            let output = AVAudioPCMBuffer(
                pcmFormat: CanonicalAudio.processingFormat, frameCapacity: capacity)
        else {
            throw WriterError.bufferAllocationFailed
        }

        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if suppliedInput {
                inputStatus.pointee = .noDataNow
                return nil
            }
            suppliedInput = true
            inputStatus.pointee = .haveData
            return buffer
        }

        if let conversionError { throw conversionError }
        // `.inputRanDry` is the normal outcome: we hand over one buffer per call.
        guard status != .error else { return nil }
        return output
    }

    private func reusableConverter(for inputFormat: AVAudioFormat) throws -> AVAudioConverter {
        if let converter, converterInputFormat == inputFormat { return converter }
        guard
            let converter = AVAudioConverter(from: inputFormat, to: CanonicalAudio.processingFormat)
        else {
            throw WriterError.converterUnavailable(from: inputFormat)
        }
        // Mixing every input channel down to mono keeps a speaker audible regardless of
        // which side of a stereo meeting mix they land on.
        converter.downmix = true
        self.converter = converter
        self.converterInputFormat = inputFormat
        return converter
    }
}

extension AVAudioPCMBuffer {
    /// A standalone copy. Capture callbacks reuse their buffers, so anything handed to
    /// another thread has to own its samples.
    func deepCopy() -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else {
            return nil
        }
        copy.frameLength = frameLength

        let channels = Int(format.channelCount)
        let frames = Int(frameLength)

        if let source = floatChannelData, let destination = copy.floatChannelData {
            for channel in 0..<channels {
                destination[channel].update(from: source[channel], count: frames)
            }
        } else if let source = int16ChannelData, let destination = copy.int16ChannelData {
            for channel in 0..<channels {
                destination[channel].update(from: source[channel], count: frames)
            }
        } else if let source = int32ChannelData, let destination = copy.int32ChannelData {
            for channel in 0..<channels {
                destination[channel].update(from: source[channel], count: frames)
            }
        } else {
            return nil
        }
        return copy
    }
}
