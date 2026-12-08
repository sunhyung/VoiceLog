@preconcurrency import AVFoundation
import Foundation

/// Extracts audio clips from recorded tracks and trims leading/trailing dead air in-place while
/// keeping both microphone and system tracks aligned with transcript timestamps.
public enum AudioClipEditor {

    public enum ClipError: Error, LocalizedError {
        case invalidRange
        case unreadableAudio(URL)
        case noAudioTracks

        public var errorDescription: String? {
            switch self {
            case .invalidRange:
                return L10n.tr("clip.error.invalidRange")
            case .unreadableAudio(let url):
                return L10n.tr("%@ 파일을 읽을 수 없습니다.", url.lastPathComponent)
            case .noAudioTracks:
                return L10n.tr("이 녹음의 오디오 파일을 찾을 수 없습니다.")
            }
        }
    }

    /// Exports `[start, end]` from `sourceURL` (WAV or M4A) to `destinationURL`.
    /// Encodes as compact AAC `.m4a` unless `destinationURL` ends in `.wav`.
    @discardableResult
    public static func exportClip(
        from sourceURL: URL,
        start: TimeInterval,
        end: TimeInterval,
        to destinationURL: URL
    ) async throws -> URL {
        let clampedStart = max(0, start)
        guard end > clampedStart + 0.05 else { throw ClipError.invalidRange }

        let tempWAV = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicelog_clip_\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempWAV) }

        try sliceToWAV(sourceURL: sourceURL, start: clampedStart, end: end, outputWAV: tempWAV)

        if destinationURL.pathExtension.lowercased() == "wav" {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.copyItem(at: tempWAV, to: destinationURL)
            return destinationURL
        }

        try await AudioCompressor.compressToM4A(sourceURL: tempWAV, destinationURL: destinationURL)
        return destinationURL
    }

    /// Trims `trackURL` in-place to `[keepingStart, keepingEnd]` preserving its file format
    /// (`.wav` or `.m4a`) via temporary file + atomic swap.
    public static func trimTrack(
        at trackURL: URL,
        keepingStart: TimeInterval,
        keepingEnd: TimeInterval
    ) async throws -> TimeInterval {
        let clampedStart = max(0, keepingStart)
        guard keepingEnd > clampedStart + 0.1 else { throw ClipError.invalidRange }

        let ext = trackURL.pathExtension.lowercased()
        let tempOut = trackURL.deletingLastPathComponent()
            .appendingPathComponent(".trim_\(UUID().uuidString).\(ext.isEmpty ? "wav" : ext)")
        defer { try? FileManager.default.removeItem(at: tempOut) }

        _ = try await exportClip(
            from: trackURL,
            start: clampedStart,
            end: keepingEnd,
            to: tempOut)

        let verified = try AVAudioFile(forReading: tempOut)
        let resultingDuration =
            Double(verified.length) / max(1, verified.processingFormat.sampleRate)

        _ = try FileManager.default.replaceItemAt(trackURL, withItemAt: tempOut)
        return resultingDuration
    }

    /// Trims all audio tracks belonging to `recording` and persists the shifted transcript,
    /// bookmarks, and chapters to `store`.
    public static func trimRecording(
        _ recording: Recording,
        in store: RecordingStore,
        keepingStart: TimeInterval,
        keepingEnd: TimeInterval
    ) async throws -> Recording {
        let clampedStart = max(0, keepingStart)
        let clampedEnd = min(max(clampedStart, keepingEnd), max(recording.duration, keepingEnd))
        guard clampedEnd > clampedStart + 0.2 else { throw ClipError.invalidRange }

        var trimmedAnyTrack = false
        var actualDuration: TimeInterval?

        for track in [AudioTrack.microphone, AudioTrack.system] {
            guard let url = await store.trackURL(for: recording, track: track),
                FileManager.default.fileExists(atPath: url.path)
            else { continue }
            let dur = try await trimTrack(
                at: url, keepingStart: clampedStart, keepingEnd: clampedEnd)
            actualDuration = max(actualDuration ?? 0, dur)
            trimmedAnyTrack = true
        }

        guard trimmedAnyTrack else { throw ClipError.noAudioTracks }

        let effectiveEnd =
            actualDuration.map { clampedStart + $0 } ?? clampedEnd
        let updated = recording.trimming(start: clampedStart, end: effectiveEnd)
        try await store.save(updated)
        return updated
    }

    // MARK: - Frame Slicing

    private static func sliceToWAV(
        sourceURL: URL,
        start: TimeInterval,
        end: TimeInterval,
        outputWAV: URL
    ) throws {
        guard let input = try? AVAudioFile(forReading: sourceURL) else {
            throw ClipError.unreadableAudio(sourceURL)
        }
        let sampleRate = input.fileFormat.sampleRate
        guard sampleRate > 0, input.length > 0 else {
            throw ClipError.unreadableAudio(sourceURL)
        }

        let startFrame = min(input.length, AVAudioFramePosition(max(0, start * sampleRate)))
        let endFrame = min(input.length, AVAudioFramePosition(max(0, end * sampleRate)))
        let totalFrames = endFrame - startFrame
        guard totalFrames > 0 else { throw ClipError.invalidRange }

        let format = input.processingFormat
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = try AVAudioFile(
            forWriting: outputWAV,
            settings: outputSettings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved)

        input.framePosition = startFrame
        let chunkSize: AVAudioFrameCount = 16_384
        var remaining = totalFrames

        while remaining > 0 {
            let toRead = AVAudioFrameCount(min(Int64(chunkSize), remaining))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: toRead) else {
                break
            }
            try input.read(into: buffer, frameCount: toRead)
            guard buffer.frameLength > 0 else { break }
            try output.write(from: buffer)
            remaining -= Int64(buffer.frameLength)
        }
    }
}
