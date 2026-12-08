import Foundation

/// Live audio-capture health warnings surfaced while a recording is active so silent-mic or
/// misrouted-system-audio mistakes are caught within seconds instead of after an hour-long call.
public enum RecordingHealthWarning: Equatable, Sendable {
    /// No audible signal has arrived on any enabled track since recording started.
    case noAudioInput
    /// System audio is arriving normally, but the microphone track has remained completely silent
    /// (typically a muted microphone or wrong input device).
    case microphoneMuted
    /// Microphone audio is arriving normally, but the system audio track has remained silent in
    /// remote-call mode (typically a wrong target app or audio routing issue).
    case noSystemAudio

    public var title: String {
        switch self {
        case .noAudioInput: return L10n.tr("health.warning.noAudio.title")
        case .microphoneMuted: return L10n.tr("health.warning.micMuted.title")
        case .noSystemAudio: return L10n.tr("health.warning.noSystem.title")
        }
    }

    public var detail: String {
        switch self {
        case .noAudioInput: return L10n.tr("health.warning.noAudio.detail")
        case .microphoneMuted: return L10n.tr("health.warning.micMuted.detail")
        case .noSystemAudio: return L10n.tr("health.warning.noSystem.detail")
        }
    }

    public var systemImage: String {
        switch self {
        case .noAudioInput: return "waveform.slash"
        case .microphoneMuted: return "mic.slash.fill"
        case .noSystemAudio: return "speaker.slash.fill"
        }
    }
}

/// Configuration for ``RecordingHealthMonitor``.
public struct RecordingHealthConfig: Equatable, Sendable {
    public var capturesMicrophone: Bool
    public var capturesSystemAudio: Bool
    public var warnsOnAudioSilence: Bool
    /// Continuous silence duration (in seconds) before auto-stopping, or `0` when disabled.
    public var autoStopSilenceDuration: TimeInterval
    /// Whether to emit a one-time reminder after the linked Calendar meeting ends.
    public var remindsOnCalendarEnd: Bool

    public var audibleThreshold: Float
    public var initialNoAudioDelay: TimeInterval
    public var singleTrackSilenceDelay: TimeInterval
    public var autoStopCountdownWindow: TimeInterval
    public var autoStopMinimumRecordingDuration: TimeInterval
    public var calendarEndGracePeriod: TimeInterval

    public init(
        capturesMicrophone: Bool = true,
        capturesSystemAudio: Bool = true,
        warnsOnAudioSilence: Bool = true,
        autoStopSilenceDuration: TimeInterval = 0,
        remindsOnCalendarEnd: Bool = false,
        audibleThreshold: Float = 0.02,
        initialNoAudioDelay: TimeInterval = 10,
        singleTrackSilenceDelay: TimeInterval = 15,
        autoStopCountdownWindow: TimeInterval = 30,
        autoStopMinimumRecordingDuration: TimeInterval = 30,
        calendarEndGracePeriod: TimeInterval = 120
    ) {
        self.capturesMicrophone = capturesMicrophone
        self.capturesSystemAudio = capturesSystemAudio
        self.warnsOnAudioSilence = warnsOnAudioSilence
        self.autoStopSilenceDuration = autoStopSilenceDuration
        self.remindsOnCalendarEnd = remindsOnCalendarEnd
        self.audibleThreshold = audibleThreshold
        self.initialNoAudioDelay = initialNoAudioDelay
        self.singleTrackSilenceDelay = singleTrackSilenceDelay
        self.autoStopCountdownWindow = autoStopCountdownWindow
        self.autoStopMinimumRecordingDuration = autoStopMinimumRecordingDuration
        self.calendarEndGracePeriod = calendarEndGracePeriod
    }
}

/// Snapshot emitted by ``RecordingHealthMonitor/tick(delta:levels:isPaused:now:meetingEndDate:)``.
public struct RecordingHealthSnapshot: Equatable, Sendable {
    public var warning: RecordingHealthWarning?
    /// Remaining seconds before auto-stop fires when inside the countdown window, else `nil`.
    public var autoStopCountdown: TimeInterval?
    /// Fires `true` once when continuous silence reaches `autoStopSilenceDuration`.
    public var shouldAutoStop: Bool
    /// Fires `true` once when the linked Calendar meeting has passed its end time + grace period.
    public var shouldRemindCalendarEnd: Bool
    public var totalSilenceDuration: TimeInterval

    public static let idle = RecordingHealthSnapshot(
        warning: nil,
        autoStopCountdown: nil,
        shouldAutoStop: false,
        shouldRemindCalendarEnd: false,
        totalSilenceDuration: 0)
}

/// Pure, deterministic state machine that monitors live audio levels during recording to:
/// 1. Catch silent/muted microphone or missing system audio within seconds.
/// 2. Trigger an opt-in countdown and automatic stop after prolonged total silence.
/// 3. Emit an opt-in one-time reminder after a linked Calendar meeting finishes.
public struct RecordingHealthMonitor: Equatable, Sendable {

    public private(set) var config: RecordingHealthConfig
    public private(set) var activeElapsed: TimeInterval = 0
    public private(set) var totalSilenceDuration: TimeInterval = 0
    public private(set) var micHasEverBeenAudible = false
    public private(set) var systemHasEverBeenAudible = false

    private var dismissedWarnings: Set<RecordingHealthWarning> = []
    private var didTriggerAutoStop = false
    private var didRemindCalendarEnd = false

    public init(config: RecordingHealthConfig) {
        self.config = config
    }

    public mutating func updateConfig(_ newConfig: RecordingHealthConfig) {
        self.config = newConfig
        if newConfig.autoStopSilenceDuration <= 0 {
            didTriggerAutoStop = false
        }
    }

    public mutating func dismissWarning(_ warning: RecordingHealthWarning) {
        dismissedWarnings.insert(warning)
    }

    /// Resets the continuous silence timer (e.g. user clicked "Keep Recording").
    public mutating func snoozeAutoStop() {
        totalSilenceDuration = 0
        didTriggerAutoStop = false
    }

    public mutating func markCalendarEndReminded() {
        didRemindCalendarEnd = true
    }

    public mutating func tick(
        delta: TimeInterval,
        levels: AudioLevels,
        isPaused: Bool,
        now: Date = Date(),
        meetingEndDate: Date? = nil
    ) -> RecordingHealthSnapshot {
        guard !isPaused else {
            return RecordingHealthSnapshot(
                warning: nil,
                autoStopCountdown: nil,
                shouldAutoStop: false,
                shouldRemindCalendarEnd: false,
                totalSilenceDuration: totalSilenceDuration)
        }

        let dt = max(0, delta)
        activeElapsed += dt

        let micAudible = config.capturesMicrophone && levels.microphone >= config.audibleThreshold
        let sysAudible = config.capturesSystemAudio && levels.system >= config.audibleThreshold

        if micAudible { micHasEverBeenAudible = true }
        if sysAudible { systemHasEverBeenAudible = true }

        let anyAudible = micAudible || sysAudible
        if anyAudible {
            totalSilenceDuration = 0
        } else {
            totalSilenceDuration += dt
        }

        // 1. Live audio input warning
        var activeWarning: RecordingHealthWarning? = nil
        if config.warnsOnAudioSilence {
            let candidate = evaluateWarning()
            if let candidate, !dismissedWarnings.contains(candidate) {
                activeWarning = candidate
            }
        }

        // 2. Opt-in prolonged silence auto-stop
        var countdown: TimeInterval? = nil
        var shouldAutoStop = false
        if config.autoStopSilenceDuration > 0,
            activeElapsed >= config.autoStopMinimumRecordingDuration,
            !didTriggerAutoStop
        {
            let remaining = config.autoStopSilenceDuration - totalSilenceDuration
            if remaining <= 0 {
                didTriggerAutoStop = true
                shouldAutoStop = true
                countdown = 0
            } else if remaining <= config.autoStopCountdownWindow {
                countdown = remaining
            }
        }

        // 3. Opt-in Calendar meeting end reminder (one-time)
        var shouldRemindEnd = false
        if config.remindsOnCalendarEnd,
            !didRemindCalendarEnd,
            let endDate = meetingEndDate,
            now >= endDate.addingTimeInterval(config.calendarEndGracePeriod)
        {
            didRemindCalendarEnd = true
            shouldRemindEnd = true
        }

        return RecordingHealthSnapshot(
            warning: activeWarning,
            autoStopCountdown: countdown,
            shouldAutoStop: shouldAutoStop,
            shouldRemindCalendarEnd: shouldRemindEnd,
            totalSilenceDuration: totalSilenceDuration)
    }

    private func evaluateWarning() -> RecordingHealthWarning? {
        let wantsMic = config.capturesMicrophone
        let wantsSys = config.capturesSystemAudio

        if wantsMic && wantsSys {
            if !micHasEverBeenAudible && !systemHasEverBeenAudible {
                return activeElapsed >= config.initialNoAudioDelay ? .noAudioInput : nil
            }
            if !micHasEverBeenAudible && systemHasEverBeenAudible {
                return activeElapsed >= config.singleTrackSilenceDelay ? .microphoneMuted : nil
            }
            if micHasEverBeenAudible && !systemHasEverBeenAudible {
                return activeElapsed >= config.singleTrackSilenceDelay ? .noSystemAudio : nil
            }
            return nil
        }

        if wantsMic {
            return (!micHasEverBeenAudible && activeElapsed >= config.initialNoAudioDelay)
                ? .noAudioInput : nil
        }

        if wantsSys {
            return (!systemHasEverBeenAudible && activeElapsed >= config.initialNoAudioDelay)
                ? .noAudioInput : nil
        }

        return nil
    }
}
