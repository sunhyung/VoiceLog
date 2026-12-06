@preconcurrency import AVFoundation
import Foundation
import OSLog

/// Compresses finished canonical WAV tracks into compact AAC (`.m4a`) files after transcription.
///
/// A one-hour dual-track 16 kHz PCM WAV recording occupies ~230 MB on disk. Encoding the tracks
/// to 32 kbps mono AAC once transcription finishes shrinks disk usage by ~88% (~28 MB/hr) while
/// keeping speech crisp for playback and future reprocessing.
public enum AudioCompressor {

    public enum CompressionError: Error, LocalizedError {
        case unreadableSource(URL)
        case noAudioTrack(URL)
        case writerSetupFailed
        case exportFailed(underlying: Error?)
        case verificationFailed

        public var errorDescription: String? {
            switch self {
            case .unreadableSource(let url):
                return L10n.tr("%@ 파일을 읽을 수 없습니다.", url.lastPathComponent)
            case .noAudioTrack(let url):
                return L10n.tr("%@에 오디오 트랙이 없습니다.", url.lastPathComponent)
            case .writerSetupFailed:
                return L10n.tr("AAC 인코더를 초기화하지 못했습니다.")
            case .exportFailed(let err):
                return L10n.tr(
                    "오디오 압축에 실패했습니다: %@",
                    err?.localizedDescription ?? L10n.tr("알 수 없는 오류"))
            case .verificationFailed:
                return L10n.tr("압축된 오디오 파일을 검증하지 못했습니다.")
            }
        }
    }

    /// Speech-optimised mono AAC bitrate (32 kbps at 16 kHz = ~14 MB/hour per track).
    public static let defaultBitRate: Int = 32_000

    private static let log = Logger(subsystem: "app.voicelog", category: "AudioCompressor")

    /// Encodes `sourceURL` (typically 16 kHz mono WAV) to an AAC `.m4a` file at `destinationURL`.
    @discardableResult
    public static func compressToM4A(
        sourceURL: URL,
        destinationURL: URL,
        bitRate: Int = defaultBitRate
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        guard let audioTrack = try await asset.loadTracks(withMediaType: .audio).first else {
            throw CompressionError.noAudioTrack(sourceURL)
        }

        let reader = try AVAssetReader(asset: asset)
        let readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: CanonicalAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let readerOutput = AVAssetReaderTrackOutput(
            track: audioTrack, outputSettings: readerOutputSettings)
        readerOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(readerOutput) else { throw CompressionError.writerSetupFailed }
        reader.add(readerOutput)

        let tempURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".tmp_\(UUID().uuidString).m4a")
        try? FileManager.default.removeItem(at: tempURL)

        let writer = try AVAssetWriter(outputURL: tempURL, fileType: .m4a)
        let writerSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: CanonicalAudio.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: writerSettings)
        writerInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(writerInput) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompressionError.writerSetupFailed
        }
        writer.add(writerInput)

        guard reader.startReading(), writer.startWriting() else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompressionError.exportFailed(underlying: reader.error ?? writer.error)
        }
        writer.startSession(atSourceTime: .zero)

        let pumpQueue = DispatchQueue(label: "app.voicelog.audiocompressor", qos: .utility)
        nonisolated(unsafe) let pumpReader = reader
        nonisolated(unsafe) let pumpReaderOutput = readerOutput
        nonisolated(unsafe) let pumpWriter = writer
        nonisolated(unsafe) let pumpWriterInput = writerInput
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pumpWriterInput.requestMediaDataWhenReady(on: pumpQueue) {
                while pumpWriterInput.isReadyForMoreMediaData {
                    if let sampleBuffer = pumpReaderOutput.copyNextSampleBuffer() {
                        if !pumpWriterInput.append(sampleBuffer) {
                            pumpWriterInput.markAsFinished()
                            continuation.resume(
                                throwing: CompressionError.exportFailed(underlying: pumpWriter.error))
                            return
                        }
                    } else {
                        pumpWriterInput.markAsFinished()
                        if pumpReader.status == .failed {
                            continuation.resume(
                                throwing: CompressionError.exportFailed(underlying: pumpReader.error))
                        } else {
                            continuation.resume()
                        }
                        return
                    }
                }
            }
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompressionError.exportFailed(underlying: writer.error)
        }

        // Verify the encoded M4A is readable and non-empty before committing it.
        guard let verified = try? AVAudioFile(forReading: tempURL), verified.length > 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw CompressionError.verificationFailed
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        return destinationURL
    }

    /// Compresses any `.wav` tracks of `recording` into `.m4a` in-place inside `store`.
    ///
    /// Saves the updated `meta.json` *before* deleting the original `.wav` files so an
    /// interrupted compression can never orphan or lose audio.
    public static func compressTracks(
        for recording: Recording,
        in store: RecordingStore
    ) async -> Recording {
        var updated = recording
        var wavsToRemove: [URL] = []

        if let micName = recording.microphoneTrackFilename,
            micName.lowercased().hasSuffix(".wav"),
            let micURL = await store.trackURL(for: recording, track: .microphone),
            FileManager.default.fileExists(atPath: micURL.path)
        {
            let m4aURL = micURL.deletingPathExtension().appendingPathExtension("m4a")
            do {
                try await compressToM4A(sourceURL: micURL, destinationURL: m4aURL)
                updated.microphoneTrackFilename = m4aURL.lastPathComponent
                wavsToRemove.append(micURL)
            } catch {
                log.warning(
                    "Mic AAC compression failed (\(error.localizedDescription)); keeping WAV.")
            }
        }

        if let sysName = recording.systemTrackFilename,
            sysName.lowercased().hasSuffix(".wav"),
            let sysURL = await store.trackURL(for: recording, track: .system),
            FileManager.default.fileExists(atPath: sysURL.path)
        {
            let m4aURL = sysURL.deletingPathExtension().appendingPathExtension("m4a")
            do {
                try await compressToM4A(sourceURL: sysURL, destinationURL: m4aURL)
                updated.systemTrackFilename = m4aURL.lastPathComponent
                wavsToRemove.append(sysURL)
            } catch {
                log.warning(
                    "System AAC compression failed (\(error.localizedDescription)); keeping WAV.")
            }
        }

        guard !wavsToRemove.isEmpty else { return recording }

        do {
            try await store.save(updated)
            for wav in wavsToRemove {
                try? FileManager.default.removeItem(at: wav)
            }
            log.info(
                "Compressed \(wavsToRemove.count) track(s) to AAC (.m4a) for recording \(recording.id.uuidString)."
            )
            return updated
        } catch {
            log.error("Failed to save recording after compression: \(error.localizedDescription)")
            return recording
        }
    }
}
