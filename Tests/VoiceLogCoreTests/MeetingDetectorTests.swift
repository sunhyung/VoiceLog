import Foundation
import Testing

@testable import VoiceLogCore

@Suite("MeetingDetector")
struct MeetingDetectorTests {

    @Test("Matches exact known video call and browser bundle IDs")
    func matchesExactBundleIDs() {
        let zoom = MeetingDetector.matchCallApp(bundleID: "us.zoom.xos")
        #expect(zoom == DetectedCallApp(bundleID: "us.zoom.xos", displayName: "Zoom"))

        let teams = MeetingDetector.matchCallApp(bundleID: "com.microsoft.teams2")
        #expect(teams == DetectedCallApp(bundleID: "com.microsoft.teams2", displayName: "Microsoft Teams"))

        let slack = MeetingDetector.matchCallApp(bundleID: "com.tinyspeck.slackmacgap")
        #expect(slack == DetectedCallApp(bundleID: "com.tinyspeck.slackmacgap", displayName: "Slack"))

        let chrome = MeetingDetector.matchCallApp(bundleID: "com.google.chrome")
        #expect(chrome == DetectedCallApp(bundleID: "com.google.chrome", displayName: "Google Chrome"))
    }

    @Test("Matches helper sub-bundle IDs to their parent call app")
    func matchesHelperSubBundles() {
        let chromeHelper = MeetingDetector.matchCallApp(bundleID: "com.google.Chrome.helper.renderer")
        #expect(chromeHelper == DetectedCallApp(bundleID: "com.google.chrome", displayName: "Google Chrome"))

        let slackHelper = MeetingDetector.matchCallApp(bundleID: "com.tinyspeck.slackmacgap.helper")
        #expect(slackHelper == DetectedCallApp(bundleID: "com.tinyspeck.slackmacgap", displayName: "Slack"))
    }

    @Test("Ignores non-call applications")
    func ignoresUnknownApps() {
        #expect(MeetingDetector.matchCallApp(bundleID: "com.apple.Music") == nil)
        #expect(MeetingDetector.matchCallApp(bundleID: "com.spotify.client") == nil)
        #expect(MeetingDetector.matchCallApp(bundleID: "app.voicelog") == nil)
    }

    @Test("State machine fires only on rising edge and respects cooldown")
    func edgeTriggeredAndCooldown() {
        var state = MeetingDetectionState(cooldown: 600)
        let zoom = DetectedCallApp(bundleID: "us.zoom.xos", displayName: "Zoom")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Rising edge: idle -> Zoom active
        #expect(state.evaluate(activeApps: [zoom], isRecording: false, now: t0) == zoom)

        // Still active on next poll -> no repeat alert
        #expect(
            state.evaluate(activeApps: [zoom], isRecording: false, now: t0.addingTimeInterval(5))
                == nil)

        // Brief mute/unmute toggle within cooldown -> suppressed
        #expect(
            state.evaluate(activeApps: [], isRecording: false, now: t0.addingTimeInterval(30))
                == nil)
        #expect(
            state.evaluate(activeApps: [zoom], isRecording: false, now: t0.addingTimeInterval(35))
                == nil)

        // Leaves call, then starts a new call after cooldown expires -> fires again
        #expect(
            state.evaluate(activeApps: [], isRecording: false, now: t0.addingTimeInterval(500))
                == nil)
        #expect(
            state.evaluate(activeApps: [zoom], isRecording: false, now: t0.addingTimeInterval(650))
                == zoom)
    }

    @Test("Suppresses alerts while already recording and after explicit snooze")
    func suppressesWhileRecordingOrSnoozed() {
        var state = MeetingDetectionState(cooldown: 900)
        let teams = DetectedCallApp(bundleID: "com.microsoft.teams2", displayName: "Microsoft Teams")
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Recording already in progress -> never alerts
        #expect(state.evaluate(activeApps: [teams], isRecording: true, now: t0) == nil)

        // Snoozed manually -> suppressed during cooldown
        state.reset()
        state.snooze(bundleID: teams.bundleID, now: t0)
        #expect(
            state.evaluate(activeApps: [teams], isRecording: false, now: t0.addingTimeInterval(60))
                == nil)

        // After reset -> alerts immediately
        state.reset()
        #expect(
            state.evaluate(activeApps: [teams], isRecording: false, now: t0.addingTimeInterval(61))
                == teams)
    }
}
