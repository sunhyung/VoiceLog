import Foundation
import Testing
@testable import VoiceLogCore

@Suite("RecordingHealthMonitor")
struct RecordingHealthMonitorTests {

    @Test("Emits noAudioInput after initial delay when all tracks stay silent, then clears on sound")
    func noAudioInputWarningAndRecovery() {
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                capturesMicrophone: true,
                capturesSystemAudio: true,
                initialNoAudioDelay: 10,
                singleTrackSilenceDelay: 15))

        let s1 = monitor.tick(delta: 9, levels: .zero, isPaused: false)
        #expect(s1.warning == nil)

        let s2 = monitor.tick(delta: 1.5, levels: .zero, isPaused: false)
        #expect(s2.warning == .noAudioInput)

        // Both tracks become audible -> warning clears immediately.
        let s3 = monitor.tick(
            delta: 0.5, levels: AudioLevels(microphone: 0.2, system: 0.2), isPaused: false)
        #expect(s3.warning == nil)
    }

    @Test("Emits microphoneMuted when system audio arrives but mic stays completely silent")
    func mutedMicrophoneDetection() {
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                capturesMicrophone: true,
                capturesSystemAudio: true,
                initialNoAudioDelay: 10,
                singleTrackSilenceDelay: 15))

        // Remote participants talk for 16s while mic is muted (0.0).
        let before = monitor.tick(
            delta: 14, levels: AudioLevels(microphone: 0, system: 0.3), isPaused: false)
        #expect(before.warning == nil)

        let warned = monitor.tick(
            delta: 2, levels: AudioLevels(microphone: 0, system: 0.3), isPaused: false)
        #expect(warned.warning == .microphoneMuted)

        // User unmutes and speaks -> warning disappears.
        let cleared = monitor.tick(
            delta: 0.5, levels: AudioLevels(microphone: 0.15, system: 0.0), isPaused: false)
        #expect(cleared.warning == nil)
    }

    @Test("Emits noSystemAudio in remote mode when mic is audible but system audio never arrives")
    func missingSystemAudioDetection() {
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                capturesMicrophone: true,
                capturesSystemAudio: true,
                initialNoAudioDelay: 10,
                singleTrackSilenceDelay: 15))

        let warned = monitor.tick(
            delta: 16, levels: AudioLevels(microphone: 0.25, system: 0), isPaused: false)
        #expect(warned.warning == .noSystemAudio)

        // Dismissing silences that specific warning.
        monitor.dismissWarning(.noSystemAudio)
        let afterDismiss = monitor.tick(
            delta: 5, levels: AudioLevels(microphone: 0.25, system: 0), isPaused: false)
        #expect(afterDismiss.warning == nil)
    }

    @Test("Mic-only mode never emits noSystemAudio")
    func micOnlyModeIgnoresSystemTrack() {
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                capturesMicrophone: true,
                capturesSystemAudio: false,
                initialNoAudioDelay: 10,
                singleTrackSilenceDelay: 15))

        let snap = monitor.tick(
            delta: 20, levels: AudioLevels(microphone: 0.25, system: 0), isPaused: false)
        #expect(snap.warning == nil)
    }

    @Test("Prolonged silence auto-stop counts down, supports snooze, and fires once")
    func autoStopCountdownSnoozeAndTrigger() {
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                capturesMicrophone: true,
                capturesSystemAudio: true,
                autoStopSilenceDuration: 180,
                autoStopCountdownWindow: 30,
                autoStopMinimumRecordingDuration: 30))

        // Active conversation for 40s.
        let active = monitor.tick(
            delta: 40, levels: AudioLevels(microphone: 0.2, system: 0.1), isPaused: false)
        #expect(active.autoStopCountdown == nil)
        #expect(active.shouldAutoStop == false)

        // 160s of silence -> 20s remaining in countdown window.
        let counting = monitor.tick(delta: 160, levels: .zero, isPaused: false)
        #expect(counting.autoStopCountdown != nil)
        #expect(abs((counting.autoStopCountdown ?? 0) - 20) < 0.001)
        #expect(counting.shouldAutoStop == false)

        // User clicks "Keep Recording" (snooze) -> resets silence timer.
        monitor.snoozeAutoStop()
        let snoozed = monitor.tick(delta: 10, levels: .zero, isPaused: false)
        #expect(snoozed.autoStopCountdown == nil)
        #expect(snoozed.shouldAutoStop == false)

        // 175 more seconds of silence (total 185s >= 180s) -> fires shouldAutoStop once.
        let triggered = monitor.tick(delta: 175, levels: .zero, isPaused: false)
        #expect(triggered.shouldAutoStop == true)

        // Subsequent tick does not double-fire.
        let next = monitor.tick(delta: 1, levels: .zero, isPaused: false)
        #expect(next.shouldAutoStop == false)
    }

    @Test("Paused recording does not accumulate silence or show warnings")
    func pausedFreezesMonitor() {
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                capturesMicrophone: true,
                capturesSystemAudio: true,
                autoStopSilenceDuration: 60,
                autoStopMinimumRecordingDuration: 10))

        let paused = monitor.tick(delta: 120, levels: .zero, isPaused: true)
        #expect(paused.warning == nil)
        #expect(paused.autoStopCountdown == nil)
        #expect(paused.shouldAutoStop == false)
        #expect(monitor.activeElapsed == 0)
        #expect(monitor.totalSilenceDuration == 0)
    }

    @Test("Calendar meeting end reminder fires once after grace period")
    func calendarMeetingEndReminder() {
        let endDate = Date(timeIntervalSince1970: 1_700_000_000)
        var monitor = RecordingHealthMonitor(
            config: RecordingHealthConfig(
                remindsOnCalendarEnd: true,
                calendarEndGracePeriod: 120))

        let beforeGrace = monitor.tick(
            delta: 1, levels: AudioLevels(microphone: 0.2, system: 0.2), isPaused: false,
            now: endDate.addingTimeInterval(60), meetingEndDate: endDate)
        #expect(beforeGrace.shouldRemindCalendarEnd == false)

        let afterGrace = monitor.tick(
            delta: 1, levels: AudioLevels(microphone: 0.2, system: 0.2), isPaused: false,
            now: endDate.addingTimeInterval(125), meetingEndDate: endDate)
        #expect(afterGrace.shouldRemindCalendarEnd == true)

        // Fires only once.
        let again = monitor.tick(
            delta: 1, levels: AudioLevels(microphone: 0.2, system: 0.2), isPaused: false,
            now: endDate.addingTimeInterval(300), meetingEndDate: endDate)
        #expect(again.shouldRemindCalendarEnd == false)
    }
}
