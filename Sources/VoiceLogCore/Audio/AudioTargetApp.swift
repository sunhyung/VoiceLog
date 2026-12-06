import AppKit
import CoreAudio
import Foundation

/// A running macOS application that can be targeted individually by CoreAudio Process Tap.
public struct AudioTargetApp: Identifiable, Hashable, Sendable, Codable {
    public let bundleID: String
    public let name: String
    /// True when at least one CoreAudio process belonging to this app is actively playing audio.
    public let isPlayingAudio: Bool

    public var id: String { bundleID }

    public init(bundleID: String, name: String, isPlayingAudio: Bool = false) {
        self.bundleID = bundleID
        self.name = name
        self.isPlayingAudio = isPlayingAudio
    }
}

/// Discovers running applications and maps a chosen app's bundle identifier to all matching
/// CoreAudio process objects (including multi-process browser/Electron audio helpers).
public enum AudioTargetAppDiscovery {

    /// Well-known call/browser apps prioritized above generic apps when none are actively playing.
    static let prioritizedBundleIDs: Set<String> = [
        "us.zoom.xos",
        "com.google.chrome",
        "company.thebrowser.browser",
        "com.apple.safari",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "com.apple.facetime",
        "com.brave.browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.cisco.webexmeetingsapp",
        "app.tuple.app",
    ]

    /// Returns whether `candidate` belongs to the target app (`bundleID`), matching either
    /// identically or as a helper sub-bundle (e.g. `com.google.Chrome.helper`).
    public static func matchesBundleID(_ candidate: String, target: String) -> Bool {
        let lhs = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rhs = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs == rhs || lhs.hasPrefix(rhs + ".")
    }

    /// Sorts candidate apps: actively playing audio first, then common meeting/browser apps,
    /// then alphabetically by localized name.
    public static func sorted(_ apps: [AudioTargetApp]) -> [AudioTargetApp] {
        apps.sorted { a, b in
            if a.isPlayingAudio != b.isPlayingAudio {
                return a.isPlayingAudio
            }
            let aPriority = prioritizedBundleIDs.contains(a.bundleID.lowercased())
            let bPriority = prioritizedBundleIDs.contains(b.bundleID.lowercased())
            if aPriority != bPriority {
                return aPriority
            }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    /// Lists running GUI applications eligible for per-app system audio capture (excluding
    /// VoiceLog itself), annotated with live CoreAudio playback status.
    public static func runningApps() -> [AudioTargetApp] {
        let ownBundleID = Bundle.main.bundleIdentifier?.lowercased()
        let activeAudioBundles = activeOutputBundleIDs()

        var byBundleID: [String: AudioTargetApp] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                let bundleID = app.bundleIdentifier, !bundleID.isEmpty
            else { continue }
            if let ownBundleID, bundleID.lowercased() == ownBundleID { continue }

            let name = app.localizedName ?? bundleID
            let playing = activeAudioBundles.contains {
                matchesBundleID($0, target: bundleID)
            }
            let key = bundleID.lowercased()
            if let existing = byBundleID[key] {
                if playing && !existing.isPlayingAudio {
                    byBundleID[key] = AudioTargetApp(
                        bundleID: existing.bundleID, name: existing.name, isPlayingAudio: true)
                }
            } else {
                byBundleID[key] = AudioTargetApp(
                    bundleID: bundleID, name: name, isPlayingAudio: playing)
            }
        }

        return sorted(Array(byBundleID.values))
    }

    /// Resolves all current CoreAudio process objects belonging to `targetBundleID`
    /// (including helper processes such as browser audio renderers).
    public static func processObjects(matchingBundleID targetBundleID: String) -> [AudioObjectID] {
        let myPID = getpid()
        let objects = allProcessObjects()
        var matched: [AudioObjectID] = []

        for obj in objects {
            let pid = processPID(of: obj)
            if pid == myPID { continue }

            if let caBundleID = processBundleID(of: obj),
                matchesBundleID(caBundleID, target: targetBundleID)
            {
                matched.append(obj)
                continue
            }

            // Some helper processes leave CoreAudio's bundle ID empty; fall back to NSRunningApplication.
            if let pid,
                let app = NSRunningApplication(processIdentifier: pid),
                let appBundleID = app.bundleIdentifier,
                matchesBundleID(appBundleID, target: targetBundleID)
            {
                matched.append(obj)
            }
        }
        return matched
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

    static func allProcessObjects() -> [AudioObjectID] {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var address = propertyAddress(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr,
            size > 0
        else { return [] }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &objects) == noErr
        else { return [] }
        return objects
    }

    private static func activeOutputBundleIDs() -> Set<String> {
        var active = Set<String>()
        for obj in allProcessObjects() {
            guard isRunningOutput(obj) else { continue }
            if let bundleID = processBundleID(of: obj), !bundleID.isEmpty {
                active.insert(bundleID)
            } else if let pid = processPID(of: obj),
                let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                !bundleID.isEmpty
            {
                active.insert(bundleID)
            }
        }
        return active
    }

    private static func isRunningOutput(_ processObject: AudioObjectID) -> Bool {
        var address = propertyAddress(kAudioProcessPropertyIsRunningOutput)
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
