import Foundation
import Testing
@testable import VoiceLogCore

@Suite("AudioTargetApp")
struct AudioTargetAppTests {

    @Test("matchesBundleID matches exact, case-insensitive, and helper sub-bundles safely")
    func bundleIDMatching() {
        #expect(AudioTargetAppDiscovery.matchesBundleID("com.google.Chrome", target: "com.google.Chrome"))
        #expect(AudioTargetAppDiscovery.matchesBundleID("com.google.chrome", target: "com.google.Chrome"))
        #expect(
            AudioTargetAppDiscovery.matchesBundleID(
                "com.google.Chrome.helper.renderer", target: "com.google.Chrome"))
        #expect(
            AudioTargetAppDiscovery.matchesBundleID(
                "us.zoom.xos.AudioHelper", target: "us.zoom.xos"))

        // Must not false-match another app sharing a prefix without a dot boundary.
        #expect(
            !AudioTargetAppDiscovery.matchesBundleID("com.google.ChromeDev", target: "com.google.Chrome"))
        #expect(!AudioTargetAppDiscovery.matchesBundleID("", target: "com.google.Chrome"))
        #expect(!AudioTargetAppDiscovery.matchesBundleID("com.google.Chrome", target: ""))
    }

    @Test("sorted puts active audio apps first, then meeting apps, then alphabetical")
    func appSortingOrder() {
        let apps = [
            AudioTargetApp(bundleID: "com.example.notes", name: "Notes", isPlayingAudio: false),
            AudioTargetApp(bundleID: "com.apple.Safari", name: "Safari", isPlayingAudio: false),
            AudioTargetApp(bundleID: "com.spotify.client", name: "Spotify", isPlayingAudio: true),
            AudioTargetApp(bundleID: "us.zoom.xos", name: "Zoom", isPlayingAudio: false),
            AudioTargetApp(bundleID: "com.apple.Preview", name: "Preview", isPlayingAudio: false),
        ]

        let sorted = AudioTargetAppDiscovery.sorted(apps)
        #expect(sorted.map(\.name) == ["Spotify", "Safari", "Zoom", "Notes", "Preview"])
    }
}
