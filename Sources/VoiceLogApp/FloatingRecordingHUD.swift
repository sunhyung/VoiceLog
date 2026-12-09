import AppKit
import Observation
import SwiftUI
import VoiceLogCore

/// Opt-in floating recording mini HUD (`NSPanel`) that stays visible above Zoom/Meet/browsers
/// while a recording is active so the user can monitor elapsed time, drop bookmarks, pause, or
/// stop without switching windows.
@MainActor
@Observable
final class FloatingHUDController {

    var isEnabled: Bool = false {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            syncVisibility()
        }
    }

    private weak var model: RecorderViewModel?
    private var panel: NSPanel?
    private var moveObserver: NSObjectProtocol?
    private var isRecording = false

    private static let enabledKey = "VoiceLog.floatingHUDEnabled"
    private static let originXKey = "VoiceLog.floatingHUDOriginX"
    private static let originYKey = "VoiceLog.floatingHUDOriginY"
    private static let hasSavedOriginKey = "VoiceLog.floatingHUDHasSavedOrigin"

    init(model: RecorderViewModel) {
        self.model = model
        self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    func update(isRecording: Bool) {
        self.isRecording = isRecording
        syncVisibility()
    }

    private func syncVisibility() {
        if isEnabled && isRecording {
            showPanel()
        } else {
            hidePanel()
        }
    }

    private func showPanel() {
        guard let model else { return }
        if let panel {
            panel.orderFrontRegardless()
            return
        }

        let contentView = FloatingRecordingHUDView(model: model) {
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                break
            }
        }
        .id(model.appLanguage)
        .environment(\.locale, model.appLanguage.effectiveLocale)
        let hosting = NSHostingView(rootView: contentView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let fitting = hosting.fittingSize
        let size = NSSize(
            width: max(300, fitting.width),
            height: max(42, fitting.height))

        let origin = resolvedOrigin(for: size)

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.panel = panel

        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak panel] _ in
            MainActor.assumeIsolated {
                guard let frame = panel?.frame else { return }
                Self.saveOrigin(frame.origin)
            }
        }
    }

    private func hidePanel() {
        if let frame = panel?.frame {
            Self.saveOrigin(frame.origin)
        }
        if let moveObserver {
            NotificationCenter.default.removeObserver(moveObserver)
            self.moveObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    private func resolvedOrigin(for size: NSSize) -> NSPoint {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.hasSavedOriginKey) {
            let saved = NSPoint(
                x: defaults.double(forKey: Self.originXKey),
                y: defaults.double(forKey: Self.originYKey))
            let candidate = NSRect(origin: saved, size: size)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(candidate) })
            {
                let visible = screen.visibleFrame
                let clampedX = min(max(saved.x, visible.minX), max(visible.minX, visible.maxX - size.width))
                let clampedY = min(max(saved.y, visible.minY), max(visible.minY, visible.maxY - size.height))
                return NSPoint(x: clampedX, y: clampedY)
            }
        }
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let visible = screen.visibleFrame
            return NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.maxY - size.height - 14)
        }
        return NSPoint(x: 400, y: 700)
    }

    private static func saveOrigin(_ origin: NSPoint) {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: hasSavedOriginKey)
        defaults.set(origin.x, forKey: originXKey)
        defaults.set(origin.y, forKey: originYKey)
    }
}

private struct FloatingRecordingHUDView: View {
    @Bindable var model: RecorderViewModel
    let onOpenMainWindow: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            // Recording / Paused indicator + timer
            HStack(spacing: 6) {
                Circle()
                    .fill(model.phase == .paused ? Color.orange : Color.red)
                    .frame(width: 8, height: 8)
                Text(timecode(model.elapsed))
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.primary)
            }

            // Compact live audio activity meter
            miniMeter

            if let countdown = model.autoStopCountdown {
                Button {
                    model.snoozeAutoStop()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "timer")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(max(1, Int(ceil(countdown))))s")
                            .font(.caption2.monospacedDigit().weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.red, in: .capsule)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("health.autoStop.hudTooltip"))
            } else if let warning = model.healthWarning {
                Image(systemName: warning.systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .help("\(warning.title) — \(warning.detail)")
            }

            Divider()
                .frame(height: 16)

            // Quick bookmark
            Button {
                model.addLiveBookmark()
                NSSound(named: "Tink")?.play()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 11, weight: .semibold))
                    if !model.liveBookmarks.isEmpty {
                        Text("\(model.liveBookmarks.count)")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                    }
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.14), in: .capsule)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("현재 위치 북마크 추가 (⌘M)"))

            // Pause / Resume
            Button {
                Task { await model.togglePause() }
            } label: {
                Image(systemName: model.phase == .paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.phase == .paused ? .orange : .primary)
                    .frame(width: 24, height: 24)
                    .background(.quaternary.opacity(0.6), in: Circle())
            }
            .buttonStyle(.plain)
            .help(model.phase == .paused ? L10n.tr("녹음 재개") : L10n.tr("녹음 일시정지"))

            // Stop recording
            Button {
                Task { await model.stopRecording() }
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(Color.red, in: Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("녹음 중지"))

            // Focus VoiceLog window
            Button(action: onOpenMainWindow) {
                Image(systemName: "macwindow")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("hud.openWindow"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: .capsule)
        .overlay(
            Capsule()
                .strokeBorder(.primary.opacity(0.14), lineWidth: 1)
        )
        .padding(4)
    }

    private var miniMeter: some View {
        let level = max(model.audioLevels.microphone, model.audioLevels.system)
        let clamped = min(max(Double(level), 0), 1)
        return HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                let threshold = Double(index + 1) * 0.22
                let active = model.phase == .recording && clamped >= threshold * 0.45
                Capsule()
                    .fill(active ? Color.green : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(6 + index * 3))
            }
        }
        .frame(height: 16)
    }

    private func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}
