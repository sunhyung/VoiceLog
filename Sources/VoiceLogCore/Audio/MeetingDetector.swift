import AppKit
import CoreAudio
import Foundation

/// A running call or browser application detected as actively using the microphone.
public struct DetectedCallApp: Equatable, Hashable, Sendable {
    public let bundleID: String
    public let displayName: String

    public init(bundleID: String, displayName: String) {
        self.bundleID = bundleID
        self.displayName = displayName
    }
}

/// Detects when a known video-call or conferencing app begins using the microphone via
/// CoreAudio's process list (`kAudioProcessPropertyIsRunningInput`), requiring no extra
/// macOS permissions beyond normal audio access.
public enum MeetingDetector {

    /// Known video-conferencing, huddle, and web-meeting browser apps.
    public static let knownCallApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.hnc.discord": "Discord",
        "com.apple.facetime": "FaceTime",
        "com.cisco.webexmeetingsapp": "Webex",
        "app.tuple.app": "Tuple",
        "com.google.chrome": "Google Chrome",
        "company.thebrowser.browser": "Arc",
        "com.apple.safari": "Safari",
        "com.brave.browser": "Brave",
        "com.microsoft.edgemac": "Microsoft Edge",
        "org.mozilla.firefox": "Firefox",
    ]

    /// Maps a CoreAudio process bundle ID (including helper sub-bundles) to a known call app.
    public static func matchCallApp(bundleID: String) -> DetectedCallApp? {
        for (knownBundleID, name) in knownCallApps {
            if AudioTargetAppDiscovery.matchesBundleID(bundleID, target: knownBundleID) {
                return DetectedCallApp(bundleID: knownBundleID, displayName: name)
            }
        }
        return nil
    }

    /// Queries CoreAudio for known call apps currently capturing microphone input
    /// (excluding VoiceLog itself).
    public static func activeMicrophoneCallApps() -> [DetectedCallApp] {
        let myPID = getpid()
        var found: [String: DetectedCallApp] = [:]

        for obj in AudioTargetAppDiscovery.allProcessObjects() {
            guard isRunningInput(obj) else { continue }
            let pid = processPID(of: obj)
            if pid == myPID { continue }

            if let bundleID = processBundleID(of: obj), let match = matchCallApp(bundleID: bundleID)
            {
                found[match.bundleID] = match
                continue
            }
            if let pid,
                let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                let match = matchCallApp(bundleID: bundleID)
            {
                found[match.bundleID] = match
            }
        }

        return found.values.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    // MARK: - CoreAudio Process Queries

    private static func propertyAddress(
        _ selector: AudioObjectPropertySelector
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func isRunningInput(_ processObject: AudioObjectID) -> Bool {
        var address = propertyAddress(kAudioProcessPropertyIsRunningInput)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard
            AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &running) == noErr
        else { return false }
        return running != 0
    }

    private static func processPID(of processObject: AudioObjectID) -> pid_t? {
        var address = propertyAddress(kAudioProcessPropertyPID)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &pid) == noErr,
            pid > 0
        else { return nil }
        return pid
    }

    private static func processBundleID(of processObject: AudioObjectID) -> String? {
        var address = propertyAddress(kAudioProcessPropertyBundleID)
        var cfValue: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard
            AudioObjectGetPropertyData(processObject, &address, 0, nil, &size, &cfValue) == noErr,
            let value = cfValue?.takeRetainedValue()
        else { return nil }
        return value as String
    }
}

/// Edge-triggered cooldown state machine for call-start alerts so brief mute/unmute toggles
/// during an ongoing call never repeatedly prompt the user.
public struct MeetingDetectionState: Sendable {
    public let cooldown: TimeInterval
    private var previouslyActiveBundleIDs: Set<String> = []
    private var lastNotifiedAt: [String: Date] = [:]

    public init(cooldown: TimeInterval = 15 * 60) {
        self.cooldown = cooldown
    }

    /// Evaluates the currently active call apps and returns an app to notify about when a
    /// new call begins while VoiceLog is idle and outside that app's cooldown window.
    public mutating func evaluate(
        activeApps: [DetectedCallApp],
        isRecording: Bool,
        now: Date = Date()
    ) -> DetectedCallApp? {
        let currentIDs = Set(activeApps.map(\.bundleID))
        let newlyStarted = activeApps.filter { !previouslyActiveBundleIDs.contains($0.bundleID) }
        previouslyActiveBundleIDs = currentIDs

        guard !isRecording else { return nil }

        for app in newlyStarted {
            if let last = lastNotifiedAt[app.bundleID], now.timeIntervalSince(last) < cooldown {
                continue
            }
            lastNotifiedAt[app.bundleID] = now
            return app
        }
        return nil
    }

    /// Suppresses repeat prompts for `bundleID` for the cooldown duration (e.g. after dismissal).
    public mutating func snooze(bundleID: String, now: Date = Date()) {
        lastNotifiedAt[bundleID] = now
    }

    public mutating func reset() {
        previouslyActiveBundleIDs.removeAll()
        lastNotifiedAt.removeAll()
    }
}
