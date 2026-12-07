import AppKit
import Foundation
import Observation
import OSLog
import UserNotifications
import VoiceLogCore

/// Monitors known video-call apps (Zoom, Teams, Slack, Discord, FaceTime, Webex, browsers)
/// for active microphone capture and prompts the user with a one-click "Start Recording"
/// banner and macOS notification.
///
/// Opt-in (`isEnabled` defaults to `false`) so VoiceLog never polls audio processes or
/// requests notification permissions unless the user explicitly enables call detection.
@MainActor
@Observable
final class MeetingMonitor {

    /// Whether automatic call detection is turned on. Persisted in `UserDefaults`.
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledDefaultsKey)
            if isEnabled {
                requestNotificationPermissionIfNeeded()
                startPolling()
            } else {
                stopPolling()
                detectedApp = nil
                state.reset()
            }
        }
    }

    /// The video-call app currently offering a one-click recording prompt, or `nil`.
    private(set) var detectedApp: DetectedCallApp?

    /// True if the user denied macOS notifications — the in-app banner still works, and
    /// Settings shows a subtle hint.
    private(set) var notificationsDenied = false

    /// Called when the user clicks "Start Recording" in the banner or macOS notification.
    var onStartRecording: (@MainActor () async -> Void)?

    private let isRecordingProvider: @MainActor () -> Bool
    private var state = MeetingDetectionState()
    private var pollTask: Task<Void, Never>?
    private var notificationDelegate: MeetingNotificationDelegate?
    private let log = Logger(subsystem: "app.voicelog", category: "MeetingMonitor")

    private static let enabledDefaultsKey = "VoiceLog.meetingDetectionEnabled"
    private static let pollInterval = Duration.seconds(3)
    private static let notificationCategoryID = "VOICELOG_MEETING_DETECTED"
    private static let startActionID = "VOICELOG_START_RECORDING"

    /// Only access `UNUserNotificationCenter` inside a real `.app` bundle; calling it from a
    /// bare SwiftPM executable or test host throws an NSInternalInconsistencyException.
    private static var canUseUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    init(isRecording: @escaping @MainActor () -> Bool) {
        self.isRecordingProvider = isRecording
        self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
        configureNotificationsIfAvailable()
        if isEnabled {
            startPolling()
        }
    }

    /// Dismisses the current banner and snoozes alerts for that app during the cooldown window.
    func dismiss() {
        if let app = detectedApp {
            state.snooze(bundleID: app.bundleID)
        }
        detectedApp = nil
    }

    /// Clears the banner and starts a recording immediately.
    func acceptAndStartRecording() {
        if let app = detectedApp {
            state.snooze(bundleID: app.bundleID)
        }
        detectedApp = nil
        Task { @MainActor in
            await onStartRecording?()
        }
    }

    /// Notifies the monitor that the recorder started/stopped so stale banners vanish promptly.
    func recorderPhaseDidChange(isRecording: Bool) {
        if isRecording {
            detectedApp = nil
        }
    }

    // MARK: - Polling

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollOnce()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func pollOnce() async {
        let recordingNow = isRecordingProvider()
        if recordingNow {
            if detectedApp != nil { detectedApp = nil }
            _ = state.evaluate(activeApps: [], isRecording: true)
            return
        }

        let activeApps = await Task.detached(priority: .utility) {
            MeetingDetector.activeMicrophoneCallApps()
        }.value

        // If a previously shown call app stopped using the mic, hide the stale banner.
        if let current = detectedApp,
            !activeApps.contains(where: { $0.bundleID == current.bundleID })
        {
            detectedApp = nil
        }

        if let newlyDetected = state.evaluate(activeApps: activeApps, isRecording: false) {
            detectedApp = newlyDetected
            log.info(
                "Detected active call app: \(newlyDetected.displayName) (\(newlyDetected.bundleID))"
            )
            postNotification(for: newlyDetected)
        }
    }

    // MARK: - macOS Notifications

    private func configureNotificationsIfAvailable() {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        let startAction = UNNotificationAction(
            identifier: Self.startActionID,
            title: L10n.tr("녹음 시작"),
            options: [.foreground])
        let category = UNNotificationCategory(
            identifier: Self.notificationCategoryID,
            actions: [startAction],
            intentIdentifiers: [],
            options: [])
        center.setNotificationCategories([category])

        let delegate = MeetingNotificationDelegate { [weak self] in
            Task { @MainActor in
                self?.acceptAndStartRecording()
            }
        }
        center.delegate = delegate
        notificationDelegate = delegate
    }

    private func requestNotificationPermissionIfNeeded() {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .notDetermined:
                do {
                    let granted = try await center.requestAuthorization(options: [.alert, .sound])
                    self.notificationsDenied = !granted
                } catch {
                    self.log.warning("Notification auth error: \(error.localizedDescription)")
                }
            case .denied:
                self.notificationsDenied = true
            default:
                self.notificationsDenied = false
            }
        }
    }

    private func postNotification(for app: DetectedCallApp) {
        guard Self.canUseUserNotifications else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = L10n.tr("meetingDetector.notification.title", app.displayName)
        content.body = L10n.tr("meetingDetector.notification.body")
        content.sound = .default
        content.categoryIdentifier = Self.notificationCategoryID

        let request = UNNotificationRequest(
            identifier: "voicelog.meeting.\(app.bundleID)",
            content: content,
            trigger: nil)
        center.add(request) { [log] error in
            if let error {
                log.warning("Failed to deliver meeting notification: \(error.localizedDescription)")
            }
        }
    }
}

private final class MeetingNotificationDelegate: NSObject, UNUserNotificationCenterDelegate,
    @unchecked Sendable
{
    private let onActivateStart: @Sendable () -> Void

    init(onActivateStart: @escaping @Sendable () -> Void) {
        self.onActivateStart = onActivateStart
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier
            || response.actionIdentifier == "VOICELOG_START_RECORDING"
        {
            onActivateStart()
        }
    }
}
