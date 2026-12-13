import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import OSLog
import os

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
        case microphoneUnavailable

        public var errorDescription: String? {
            switch self {
            case .microphoneUnavailable:
                return "The microphone reported no usable input format."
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
    private let microphoneUID: String?
    private let systemAudioTargetBundleID: String?
    private let log = Logger(subsystem: "app.voicelog", category: "CaptureSession")
    private let levelMonitor = AudioLevelMonitor()

    private var microphone: MicrophoneCapture?
    private var systemAudio: SystemAudioCapture?
    private var microphoneWriter: TrackWriter?
    private var systemWriter: TrackWriter?
    private var startHostSeconds: TimeInterval?
    private var pausedAtHostSeconds: TimeInterval?
    private var accumulatedPauseSeconds: TimeInterval = 0

    /// Sees every microphone buffer as it is captured. Used for live captions; `nil` when the
    /// caller does not want them, which costs the capture path nothing.
    private let onMicrophoneBuffer: (@Sendable (CapturedAudio) -> Void)?
    /// Sees every system-audio buffer as it is captured so remote participants also appear in
    /// live captions and the mid-meeting AI Copilot.
    private let onSystemAudioBuffer: (@Sendable (CapturedAudio) -> Void)?

    public init(
        directory: URL,
        capturesMicrophone: Bool = true,
        capturesSystemAudio: Bool = true,
        microphoneUID: String? = nil,
        systemAudioTargetBundleID: String? = nil,
        onMicrophoneBuffer: (@Sendable (CapturedAudio) -> Void)? = nil,
        onSystemAudioBuffer: (@Sendable (CapturedAudio) -> Void)? = nil
    ) {
        self.directory = directory
        self.capturesMicrophone = capturesMicrophone
        self.capturesSystemAudio = capturesSystemAudio
        self.microphoneUID = microphoneUID
        self.systemAudioTargetBundleID = systemAudioTargetBundleID
        self.onMicrophoneBuffer = onMicrophoneBuffer
        self.onSystemAudioBuffer = onSystemAudioBuffer
    }

    public var isRunning: Bool { startHostSeconds != nil }
    public var isPaused: Bool { pausedAtHostSeconds != nil }

    /// Instantaneous audio levels (`0…1`) for the microphone and system-audio tracks.
    public var currentLevels: AudioLevels {
        isPaused ? .zero : levelMonitor.snapshot()
    }

    /// Active recorded time in seconds (excluding paused intervals), or 0 when not running.
    public var elapsed: TimeInterval {
        guard let startHostSeconds else { return 0 }
        let reference = pausedAtHostSeconds ?? AVAudioTime.seconds(forHostTime: mach_absolute_time())
        return max(0, reference - startHostSeconds - accumulatedPauseSeconds)
    }

    public func start() async throws {
        guard startHostSeconds == nil else { throw SessionError.alreadyRunning }
        guard capturesMicrophone || capturesSystemAudio else { throw SessionError.noTracksEnabled }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if capturesMicrophone {
            guard await Self.requestMicrophoneAccess() else {
                throw SessionError.microphonePermissionDenied
            }
            microphoneWriter = TrackWriter(
                url: directory.appendingPathComponent("mic.wav"), label: "mic")
        }
        if capturesSystemAudio {
            systemWriter = TrackWriter(
                url: directory.appendingPathComponent("system.wav"), label: "system")
        }

        // One clock for both tracks. Each writer pads its own head with silence so that a
        // source which takes longer to start still lines up with session time.
        let start = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        startHostSeconds = start
        pausedAtHostSeconds = nil
        accumulatedPauseSeconds = 0
        levelMonitor.reset()

        do {
            try await startCaptureSources(effectiveStartHostSeconds: start)
        } catch {
            // Never leave a half-started session behind: a running engine with no writer
            // would keep the mic light on with nowhere to put the audio.
            await teardown()
            throw error
        }
    }

    /// Suspends audio capture without closing the track files, excluding paused time from the
    /// final recording.
    public func pause() async {
        guard startHostSeconds != nil, pausedAtHostSeconds == nil else { return }
        pausedAtHostSeconds = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        microphone?.stop()
        await systemAudio?.stop()
        microphone = nil
        systemAudio = nil
        levelMonitor.reset()
        log.info("Capture paused at \(self.elapsed, format: .fixed(precision: 1))s")
    }

    /// Resumes a paused capture seamlessly on the same track files.
    public func resume() async throws {
        guard let startHostSeconds, let pausedAt = pausedAtHostSeconds else { return }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        accumulatedPauseSeconds += max(0, now - pausedAt)
        pausedAtHostSeconds = nil
        levelMonitor.reset()

        // Shifting the effective session start forward by total pause duration keeps both tracks
        // aligned at the exact frame offset where they left off, without writing dead air.
        let effectiveStart = startHostSeconds + accumulatedPauseSeconds
        do {
            try await startCaptureSources(effectiveStartHostSeconds: effectiveStart)
            log.info("Capture resumed at \(self.elapsed, format: .fixed(precision: 1))s")
        } catch {
            pausedAtHostSeconds = now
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

    private func startCaptureSources(effectiveStartHostSeconds: TimeInterval) async throws {
        let monitor = self.levelMonitor
        if let microphoneWriter {
            let capture = MicrophoneCapture(
                writer: microphoneWriter,
                deviceUID: microphoneUID,
                observer: onMicrophoneBuffer,
                onLevel: { level in monitor.updateMicrophone(level) })
            try capture.start(sessionStartHostSeconds: effectiveStartHostSeconds)
            microphone = capture
        }
        if let systemWriter {
            let capture = SystemAudioCapture(
                writer: systemWriter,
                targetAppBundleID: systemAudioTargetBundleID,
                observer: onSystemAudioBuffer,
                onLevel: { level in monitor.updateSystem(level) })
            try await capture.start(sessionStartHostSeconds: effectiveStartHostSeconds)
            systemAudio = capture
        }
    }

    private func teardown() async {
        microphone?.stop()
        await systemAudio?.stop()
        microphone = nil
        systemAudio = nil
        microphoneWriter = nil
        systemWriter = nil
        startHostSeconds = nil
        pausedAtHostSeconds = nil
        accumulatedPauseSeconds = 0
        levelMonitor.reset()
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

/// Taps the selected (or default) input device and appends it to a track file.
///
/// `AVAudioEngine` stops itself — silently, with no error — whenever the audio hardware
/// configuration changes: AirPods connecting or switching to HFP, a call app reformatting the
/// input, the default input device changing, or the Mac waking from sleep. Without recovery the
/// rest of the meeting is simply never written, and the transcript ends wherever the engine died.
/// Two independent guards restart it on the same track file (``TrackWriter`` pads the gap with
/// silence so *file time == session time* holds):
/// 1. `AVAudioEngineConfigurationChange` notifications.
/// 2. A watchdog that restarts the engine if no buffer has arrived for ``stallTimeout`` seconds,
///    covering stops that never post a notification.
final class MicrophoneCapture: @unchecked Sendable {

    /// No buffer for this long means the engine is no longer delivering audio.
    static let stallTimeout: TimeInterval = 4
    private static let watchdogInterval: TimeInterval = 2
    private static let restartDebounce: TimeInterval = 0.3

    private var engine = AVAudioEngine()
    private let writer: TrackWriter
    private let deviceUID: String?
    private let log = Logger(subsystem: "app.voicelog", category: "MicrophoneCapture")
    /// Serializes start, stop, and restarts. Everything below is touched only on this queue.
    private let controlQueue = DispatchQueue(label: "app.voicelog.mic.control", qos: .userInitiated)
    private var isTapped = false
    private var isRunning = false
    private var sessionStartHostSeconds: TimeInterval = 0
    private var configObserver: NSObjectProtocol?
    private var watchdog: DispatchSourceTimer?
    private var pendingRestart: DispatchWorkItem?
    /// Host time (seconds) of the last buffer delivered by the tap. Written on the audio thread.
    private let lastBufferHostSeconds = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)

    /// Sees each buffer after it has been written, for live captions.
    private let observer: (@Sendable (CapturedAudio) -> Void)?
    private let onLevel: (@Sendable (Float) -> Void)?

    init(
        writer: TrackWriter,
        deviceUID: String? = nil,
        observer: (@Sendable (CapturedAudio) -> Void)? = nil,
        onLevel: (@Sendable (Float) -> Void)? = nil
    ) {
        self.writer = writer
        self.deviceUID = deviceUID
        self.observer = observer
        self.onLevel = onLevel
    }

    func start(sessionStartHostSeconds: TimeInterval) throws {
        try controlQueue.sync {
            self.sessionStartHostSeconds = sessionStartHostSeconds
            try startEngineLocked()
            isRunning = true
            startWatchdogLocked()
        }
    }

    func stop() {
        controlQueue.sync {
            isRunning = false
            pendingRestart?.cancel()
            pendingRestart = nil
            watchdog?.cancel()
            watchdog = nil
            stopEngineLocked()
        }
    }

    // MARK: - Engine lifecycle (`controlQueue` only)

    private func startEngineLocked() throws {
        let input = engine.inputNode
        let sessionStartHostSeconds = self.sessionStartHostSeconds

        // Bind a specific microphone if requested and currently connected; fall back silently
        // to the system default if the chosen device was unplugged.
        if let deviceUID,
            let deviceID = AudioInputDevice.deviceID(forUID: deviceUID),
            let audioUnit = input.audioUnit
        {
            var dev = deviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &dev,
                UInt32(MemoryLayout<AudioObjectID>.size))
            if status != noErr {
                log.warning(
                    "Could not select microphone UID \(deviceUID, privacy: .public) (status \(status)); using default."
                )
            }
        }

        // The tap format must match the hardware; resampling to 16 kHz happens in TrackWriter.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureSession.SessionError.microphoneUnavailable
        }

        let lastBuffer = self.lastBufferHostSeconds
        input.installTap(onBus: 0, bufferSize: 4096, format: format) {
            [writer, observer, onLevel] buffer, time in
            let hostSeconds =
                time.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: time.hostTime)
                : AVAudioTime.seconds(forHostTime: mach_absolute_time())
            lastBuffer.withLock { $0 = hostSeconds }
            if let onLevel {
                onLevel(AudioLevels.normalizedLevel(from: buffer))
            }
            let sessionTime = hostSeconds - sessionStartHostSeconds
            // Writing the file comes first. The observer drives live captions, which are a
            // convenience — the recording is the part that cannot be recreated, so nothing the
            // observer does may come before persisting the audio.
            writer.append(buffer, atSessionTime: max(0, sessionTime))
            if let observer, let copy = CapturedAudio(copying: buffer) { observer(copy) }
        }
        isTapped = true

        // Counted from now, so the watchdog gives a freshly (re)started engine a full timeout.
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        lastBuffer.withLock { $0 = now }

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.scheduleRestart(reason: "audio engine configuration changed")
        }

        engine.prepare()
        try engine.start()
        log.info("Microphone capture started at \(format.sampleRate) Hz.")
    }

    private func stopEngineLocked() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        if isTapped {
            engine.inputNode.removeTap(onBus: 0)
            isTapped = false
        }
        if engine.isRunning { engine.stop() }
    }

    private func scheduleRestart(reason: String) {
        controlQueue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.pendingRestart?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.restartLocked(reason: reason) }
            self.pendingRestart = work
            self.controlQueue.asyncAfter(deadline: .now() + Self.restartDebounce, execute: work)
        }
    }

    private func restartLocked(reason: String) {
        guard isRunning else { return }
        pendingRestart = nil
        log.notice("Restarting microphone capture (\(reason, privacy: .public)).")
        stopEngineLocked()
        // A fresh engine picks up the new hardware format and default device cleanly; reusing
        // one whose configuration changed underneath it can start yet deliver nothing.
        engine = AVAudioEngine()
        do {
            try startEngineLocked()
        } catch {
            // The device may still be settling (Bluetooth renegotiating). The watchdog retries.
            log.error(
                "Microphone restart failed: \(error.localizedDescription, privacy: .public)")
            stopEngineLocked()
        }
    }

    private func startWatchdogLocked() {
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(
            deadline: .now() + Self.watchdogInterval, repeating: Self.watchdogInterval)
        timer.setEventHandler { [weak self] in
            guard let self, self.isRunning, self.pendingRestart == nil else { return }
            let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            let last = self.lastBufferHostSeconds.withLock { $0 }
            if !self.engine.isRunning || now - last > Self.stallTimeout {
                self.restartLocked(
                    reason: String(format: "no audio buffers for %.1fs", now - last))
            }
        }
        timer.resume()
        watchdog = timer
    }
}
