import AVFoundation
import CoreMedia
import Foundation
import OSLog
import ScreenCaptureKit

/// Captures everything the Mac is playing — i.e. the remote participants of a call —
/// via ScreenCaptureKit, and appends it to a track file.
///
/// `excludesCurrentProcessAudio` is the reason this uses ScreenCaptureKit rather than a
/// Core Audio process tap: VoiceLog's own playback (previewing a past recording while a new
/// one runs) never feeds back into the capture.
///
/// The stream is configured with a 2×2 video frame that is never consumed. ScreenCaptureKit
/// requires a display-backed filter, but no screen output is registered, so no frames are
/// encoded and nothing about the user's screen is read.
public final class SystemAudioCapture: NSObject, @unchecked Sendable {

    public enum CaptureError: Error, LocalizedError {
        case noDisplayAvailable
        case permissionDenied(underlying: Error)

        public var errorDescription: String? {
            switch self {
            case .noDisplayAvailable:
                return "No display is available to attach the system-audio capture to."
            case .permissionDenied(let underlying):
                return """
                    Screen Recording permission is required to capture meeting audio. \
                    (\(underlying.localizedDescription))
                    """
            }
        }
    }

    private let writer: TrackWriter
    private let log = Logger(subsystem: "app.voicelog", category: "SystemAudioCapture")
    private let sampleQueue = DispatchQueue(label: "app.voicelog.systemaudio", qos: .userInitiated)

    private var stream: SCStream?
    /// Host-clock seconds at which the recording session began, used to place the first
    /// buffer at the right offset inside the track file.
    private var sessionStartHostSeconds: TimeInterval = 0

    public init(writer: TrackWriter) {
        self.writer = writer
    }

    public func start(sessionStartHostSeconds: TimeInterval) async throws {
        self.sessionStartHostSeconds = sessionStartHostSeconds

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
        } catch {
            // ScreenCaptureKit reports a missing TCC grant as a generic failure here.
            throw CaptureError.permissionDenied(underlying: error)
        }

        guard let display = content.displays.first else {
            throw CaptureError.noDisplayAvailable
        }

        let filter = SCContentFilter(
            display: display, excludingApplications: [], exceptingWindows: [])

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        // Smallest legal frame; no screen output is registered so these are never produced.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 6

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
        try await stream.startCapture()
        self.stream = stream
        log.info("System audio capture started on display \(display.displayID).")
    }

    public func stop() async {
        guard let stream else { return }
        self.stream = nil
        do {
            try await stream.stopCapture()
        } catch {
            log.error("Stopping system audio capture failed: \(error.localizedDescription)")
        }
    }
}

extension SystemAudioCapture: SCStreamOutput {
    public func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        guard
            let formatDescription = sampleBuffer.formatDescription,
            let asbd = formatDescription.audioStreamBasicDescription
        else { return }

        var streamDescription = asbd
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else { return }

        let sessionTime = max(
            0, sampleBuffer.presentationTimeStamp.seconds - sessionStartHostSeconds)

        // `bufferListNoCopy` borrows the sample buffer's memory, so the hand-off to the writer
        // (which deep-copies) has to happen inside this closure.
        try? sampleBuffer.withAudioBufferList { audioBufferList, _ in
            guard
                let pcm = AVAudioPCMBuffer(
                    pcmFormat: format, bufferListNoCopy: audioBufferList.unsafePointer)
            else { return }
            writer.append(pcm, atSessionTime: sessionTime)
        }
    }
}

extension SystemAudioCapture: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("System audio stream stopped unexpectedly: \(error.localizedDescription)")
        self.stream = nil
    }
}
