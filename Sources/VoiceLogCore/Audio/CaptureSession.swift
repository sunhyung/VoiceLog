import AVFoundation
import Foundation
import OSLog

/// What a finished capture produced.
public struct CaptureResult: Sendable {
    public var microphoneTrackURL: URL?
    public var systemTrackURL: URL?
    /// Length of the longer track, in seconds.
    public var duration: TimeInterval

    /// Public so callers outside the library — evaluation tools, tests — can run
    /// ``MeetingProcessor`` over existing files without going through a live capture.
    public init(
        microphoneTrackURL: URL? = nil, systemTrackURL: URL? = nil, duration: TimeInterval = 0
    ) {
        self.microphoneTrackURL = microphoneTrackURL
        self.systemTrackURL = systemTrackURL
        self.duration = duration
    }
}

/// Records a meeting as two independent tracks: the local microphone and the system mix.
///
/// Recording them separately — rather than mixing to one file — is the single decision that
/// makes speaker attribution reliable. The local user's voice physically cannot appear on the
/// system track, so "me vs. them" needs no model at all; the diarizer's harder job is reduced
/// to telling the *remote* participants apart from each other.
public actor CaptureSession {

    public enum SessionError: Error, LocalizedError {
        case microphonePermissionDenied
        case alreadyRunning
        case notRunning
        case noTracksEnabled

        public var errorDescription: String? {
            switch self {
            case .microphonePermissionDenied:
                return """
                    Microphone access was denied. Grant it in \
                    System Settings › Privacy & Security › Microphone.
                    """
            case .alreadyRunning:
                return "A recording is already in progress."
            case .notRunning:
                return "No recording is in progress."
            case .noTracksEnabled:
                return "Enable at least one of microphone or system audio."
            }
        }
    }

    private let directory: URL
    private let capturesMicrophone: Bool
    private let capturesSystemAudio: Bool
    private let log = Logger(subsystem: "app.voicelog", category: "CaptureSession")

    private var microphone: MicrophoneCapture?
    private var systemAudio: SystemAudioCapture?
    private var microphoneWriter: TrackWriter?
    private var systemWriter: TrackWriter?
    private var startHostSeconds: TimeInterval?

    /// Sees every microphone buffer as it is captured. Used for live captions; `nil` when the
    /// caller does not want them, which costs the capture path nothing.
    private let onMicrophoneBuffer: (@Sendable (CapturedAudio) -> Void)?

    public init(
        directory: URL,
        capturesMicrophone: Bool = true,
        capturesSystemAudio: Bool = true,
        onMicrophoneBuffer: (@Sendable (CapturedAudio) -> Void)? = nil
    ) {
        self.directory = directory
        self.capturesMicrophone = capturesMicrophone
        self.capturesSystemAudio = capturesSystemAudio
        self.onMicrophoneBuffer = onMicrophoneBuffer
    }

    public var isRunning: Bool { startHostSeconds != nil }

    /// Elapsed recording time in seconds, or 0 when not running.
    public var elapsed: TimeInterval {
        guard let startHostSeconds else { return 0 }
        return max(0, AVAudioTime.seconds(forHostTime: mach_absolute_time()) - startHostSeconds)
    }

    public func start() async throws {
        guard startHostSeconds == nil else { throw SessionError.alreadyRunning }
        guard capturesMicrophone || capturesSystemAudio else { throw SessionError.noTracksEnabled }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // One clock for both tracks. Each writer pads its own head with silence so that a
        // source which takes longer to start still lines up with session time.
        let start = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        startHostSeconds = start

        do {
            if capturesMicrophone {
                guard await Self.requestMicrophoneAccess() else {
                    throw SessionError.microphonePermissionDenied
                }
                let writer = TrackWriter(
                    url: directory.appendingPathComponent("mic.wav"), label: "mic")
                let capture = MicrophoneCapture(writer: writer, observer: onMicrophoneBuffer)
                try capture.start(sessionStartHostSeconds: start)
                microphoneWriter = writer
                microphone = capture
            }

            if capturesSystemAudio {
                let writer = TrackWriter(
                    url: directory.appendingPathComponent("system.wav"), label: "system")
                let capture = SystemAudioCapture(writer: writer)
                try await capture.start(sessionStartHostSeconds: start)
                systemWriter = writer
                systemAudio = capture
            }
        } catch {
            // Never leave a half-started session behind: a running engine with no writer
            // would keep the mic light on with nowhere to put the audio.
            await teardown()
            throw error
        }
    }

    public func stop() async throws -> CaptureResult {
        guard startHostSeconds != nil else { throw SessionError.notRunning }

        microphone?.stop()
        await systemAudio?.stop()

        var duration: TimeInterval = 0
        var micURL: URL?
        var systemURL: URL?

        if let microphoneWriter {
            duration = max(duration, try microphoneWriter.finish())
            micURL = microphoneWriter.url
        }
        if let systemWriter {
            duration = max(duration, try systemWriter.finish())
            systemURL = systemWriter.url
        }

        await teardown()

        log.info("Capture finished: \(duration, format: .fixed(precision: 1))s")
        return CaptureResult(
            microphoneTrackURL: micURL, systemTrackURL: systemURL, duration: duration)
    }

    private func teardown() async {
        microphone?.stop()
        await systemAudio?.stop()
        microphone = nil
        systemAudio = nil
        microphoneWriter = nil
        systemWriter = nil
        startHostSeconds = nil
    }

    private static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}

/// An audio buffer that has been copied out of the capture callback, and is therefore safe to
/// hand to another task.
///
/// The buffer an `installTap` callback receives belongs to the audio engine and is refilled as
/// soon as the callback returns. Passing that buffer to an actor would mean reading whatever
/// audio arrived next — the compiler flags it, and it is a real read of recycled memory, not a
/// pedantic warning. Copying first is what makes the hand-off sound, and this wrapper is where
/// that guarantee is stated.
public struct CapturedAudio: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer

    /// Deep-copies `source`. Returns `nil` when allocation fails, which the caller treats as a
    /// dropped caption frame rather than a recording failure.
    init?(copying source: AVAudioPCMBuffer) {
        guard
            let copy = AVAudioPCMBuffer(
                pcmFormat: source.format, frameCapacity: source.frameLength)
        else { return nil }
        copy.frameLength = source.frameLength

        let channels = Int(source.format.channelCount)
        let frames = Int(source.frameLength)
        if let from = source.floatChannelData, let to = copy.floatChannelData {
            for channel in 0..<channels {
                to[channel].update(from: from[channel], count: frames)
            }
        } else if let from = source.int16ChannelData, let to = copy.int16ChannelData {
            for channel in 0..<channels {
                to[channel].update(from: from[channel], count: frames)
            }
        } else {
            return nil
        }
        self.buffer = copy
    }
}

/// Taps the default input device and appends it to a track file.
final class MicrophoneCapture: @unchecked Sendable {

    private let engine = AVAudioEngine()
    private let writer: TrackWriter
    private let log = Logger(subsystem: "app.voicelog", category: "MicrophoneCapture")
    private var isTapped = false

    /// Sees each buffer after it has been written, for live captions.
    private let observer: (@Sendable (CapturedAudio) -> Void)?

    init(writer: TrackWriter, observer: (@Sendable (CapturedAudio) -> Void)? = nil) {
        self.writer = writer
        self.observer = observer
    }

    func start(sessionStartHostSeconds: TimeInterval) throws {
        let input = engine.inputNode
        // The tap format must match the hardware; resampling to 16 kHz happens in TrackWriter.
        let format = input.outputFormat(forBus: 0)

        input.installTap(onBus: 0, bufferSize: 4096, format: format) {
            [writer, observer] buffer, time in
            let sessionTime =
                time.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: time.hostTime) - sessionStartHostSeconds
                : 0
            // Writing the file comes first. The observer drives live captions, which are a
            // convenience — the recording is the part that cannot be recreated, so nothing the
            // observer does may come before persisting the audio.
            writer.append(buffer, atSessionTime: max(0, sessionTime))
            if let observer, let copy = CapturedAudio(copying: buffer) { observer(copy) }
        }
        isTapped = true

        engine.prepare()
        try engine.start()
        log.info("Microphone capture started at \(format.sampleRate) Hz.")
    }

    func stop() {
        if isTapped {
            engine.inputNode.removeTap(onBus: 0)
            isTapped = false
        }
        if engine.isRunning { engine.stop() }
    }
}
