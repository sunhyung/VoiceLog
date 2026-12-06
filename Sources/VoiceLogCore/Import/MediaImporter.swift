import AVFoundation
import Foundation
import OSLog
import UniformTypeIdentifiers

/// Converts an arbitrary audio or video file into the 16 kHz mono track the models expect.
///
/// This is what turns VoiceLog from a recorder into a transcriber: without it the app can only
/// process audio it captured itself. Everything built on top — batch conversion, watched
/// folders, podcast and video import — reduces to "get a canonical track, then run the
/// pipeline", so this is the one conversion worth doing well.
///
/// `AVAssetReader` is used rather than `AVAudioFile` because the latter cannot open compressed
/// or video containers. Anything AVFoundation can decode works here, including the audio track
/// of an `.mp4` or `.mov`.
public enum MediaImporter {

    public enum ImportError: Error, LocalizedError {
        case unreadable(URL)
        case noAudioTrack(URL)
        case conversionFailed(underlying: Error?)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let url):
                return L10n.tr("%@ 파일을 열 수 없습니다.", url.lastPathComponent)
            case .noAudioTrack(let url):
                return L10n.tr("%@에 오디오 트랙이 없습니다.", url.lastPathComponent)
            case .conversionFailed(let underlying):
                let detail = underlying?.localizedDescription ?? L10n.tr("알 수 없는 오류")
                return L10n.tr("오디오 변환에 실패했습니다: %@", detail)
            }
        }
    }

    /// Container types worth offering in an open panel or accepting from a drop.
    ///
    /// Deliberately broad: users drop whatever their recorder produced, and AVFoundation
    /// decodes far more than the handful of extensions people expect.
    public static var supportedContentTypes: [UTType] {
        [.audio, .movie, .mpeg4Movie, .mpeg4Audio, .mp3, .wav, .aiff, .quickTimeMovie]
    }

    private static let log = Logger(subsystem: "app.voicelog", category: "MediaImporter")

    /// Decodes `sourceURL` and writes a canonical 16 kHz mono WAV to `destinationURL`.
    ///
    /// - Parameter onProgress: Fraction complete, 0…1, based on decoded duration.
    /// - Returns: Duration of the written track in seconds.
    @discardableResult
    public static func convertToCanonicalTrack(
        from sourceURL: URL,
        to destinationURL: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> TimeInterval {
        let asset = AVURLAsset(url: sourceURL)

        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            // A video with no audio, or a file AVFoundation cannot parse at all.
            if (try? await asset.load(.duration)) == nil { throw ImportError.unreadable(sourceURL) }
            throw ImportError.noAudioTrack(sourceURL)
        }

        let totalSeconds = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)

        // Ask the reader for exactly the canonical format so no second conversion is needed.
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: CanonicalAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ImportError.conversionFailed(underlying: nil) }
        reader.add(output)

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destinationURL)

        var file: AVAudioFile? = try AVAudioFile(
            forWriting: destinationURL, settings: CanonicalAudio.fileSettings)
        defer { file = nil }  // finalizes the WAV header

        guard reader.startReading() else {
            throw ImportError.conversionFailed(underlying: reader.error)
        }

        var framesWritten: AVAudioFramePosition = 0
        while let sampleBuffer = output.copyNextSampleBuffer() {
            try appendSamples(from: sampleBuffer, to: file, framesWritten: &framesWritten)

            if totalSeconds > 0, let onProgress {
                let seconds = Double(framesWritten) / CanonicalAudio.sampleRate
                onProgress(min(1, seconds / totalSeconds))
            }
        }

        if reader.status == .failed {
            throw ImportError.conversionFailed(underlying: reader.error)
        }

        let duration = Double(framesWritten) / CanonicalAudio.sampleRate
        log.info(
            "Imported \(sourceURL.lastPathComponent, privacy: .public): \(duration, format: .fixed(precision: 1))s"
        )
        onProgress?(1)
        return duration
    }

    /// Whether AVFoundation can decode this file, cheap enough to call before showing an error.
    public static func canImport(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return false }
        return !tracks.isEmpty
    }

    // MARK: - Sample plumbing

    private static func appendSamples(
        from sampleBuffer: CMSampleBuffer,
        to file: AVAudioFile?,
        framesWritten: inout AVAudioFramePosition
    ) throws {
        defer { CMSampleBufferInvalidate(sampleBuffer) }
        guard let file,
            let formatDescription = sampleBuffer.formatDescription,
            let asbd = formatDescription.audioStreamBasicDescription
        else { return }

        var streamDescription = asbd
        guard let sourceFormat = AVAudioFormat(streamDescription: &streamDescription) else {
            return
        }

        var written: AVAudioFramePosition = 0
        try sampleBuffer.withAudioBufferList { audioBufferList, _ in
            guard
                let interleaved = AVAudioPCMBuffer(
                    pcmFormat: sourceFormat, bufferListNoCopy: audioBufferList.unsafePointer)
            else { return }

            // AVAudioFile.write expects the file's processingFormat (Float32), not the Int16
            // the reader produced, so convert before handing it over.
            guard
                let converter = AVAudioConverter(from: sourceFormat, to: file.processingFormat),
                let converted = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: interleaved.frameLength)
            else { return }

            var error: NSError?
            var supplied = false
            _ = converter.convert(to: converted, error: &error) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return interleaved
            }
            if let error { throw error }
            guard converted.frameLength > 0 else { return }

            try file.write(from: converted)
            written = AVAudioFramePosition(converted.frameLength)
        }
        framesWritten += written
    }
}
