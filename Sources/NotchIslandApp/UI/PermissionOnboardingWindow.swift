import AppKit
import CoreGraphics
import SwiftUI

/// Standalone floating Permission Onboarding window shown automatically at launch whenever
/// Accessibility or Screen Recording permission is missing. When the user clicks to open a System
/// Settings privacy pane, the window smoothly docks right beneath the System Settings window so the
/// draggable `NotchIsland.app` chip sits directly under the permission list for effortless drag-in.
final class PermissionOnboardingWindow: NSPanel {
    private static let panelSize = CGSize(width: 404, height: 296)
    private weak var controller: NotchIslandController?
    private var dockTask: Task<Void, Never>?

    init(controller: NotchIslandController) {
        self.controller = controller
        super.init(
            contentRect: CGRect(origin: .zero, size: Self.panelSize),
            styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = NSColor(white: 0.08, alpha: 0.98)
        collectionBehavior = [.moveToActiveSpace, .ignoresCycle]
        title = "刘海灵动岛 · 权限配置"

        let hosting = NSHostingView(rootView: PermissionOnboardingView(controller: controller, window: self))
        hosting.sizingOptions = []
        contentView = hosting
    }

    func presentCenteredOrDocked() {
        if !isVisible {
            if let screen = NotchWindowLayout.activeScreen() {
                let visible = screen.visibleFrame
                let origin = CGPoint(
                    x: visible.midX - Self.panelSize.width * 0.5,
                    y: visible.midY - Self.panelSize.height * 0.5 + 30
                )
                setFrame(CGRect(origin: origin, size: Self.panelSize), display: true)
            } else {
                center()
            }
        }
        orderFrontRegardless()
        controller?.startOnboardingPermissionPolling()
    }

    func dismissWindow() {
        dockTask?.cancel()
        dockTask = nil
        orderOut(nil)
        controller?.stopOnboardingPermissionPolling()
    }

    override func close() {
        dismissWindow()
    }

    /// Opens the requested System Settings privacy pane and automatically docks this window
    /// right beneath the System Settings window so `NotchIsland.app` can be dragged straight up into it.
    func openSettingsAndAutoDock(urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
        dockTask?.cancel()
        dockTask = Task { [weak self] in
            // Poll briefly while System Settings launches / animates to the privacy pane.
            for delayMs in [380, 450, 650] {
                do {
                    try await Task.sleep(for: .milliseconds(delayMs))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, self.isVisible else { return }
                if self.dockBelowSystemSettingsWindow() {
                    return
                }
            }
        }
    }

    @discardableResult
    private func dockBelowSystemSettingsWindow() -> Bool {
        guard let settingsRect = Self.systemSettingsAppKitFrame() else { return false }
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(settingsRect) })
            ?? NotchWindowLayout.activeScreen()
        guard let screen else { return false }
        let visible = screen.visibleFrame
        let size = frame.size
        let gap: CGFloat = 10

        // Preferred position: centered directly beneath the System Settings window (right under the permission list).
        var targetX = settingsRect.midX - size.width * 0.5
        var targetY = settingsRect.minY - gap - size.height

        if targetY < visible.minY + 8 {
            // If System Settings reaches the bottom edge, dock neatly to its right (or left) aligned near the bottom list.
            if settingsRect.maxX + gap + size.width <= visible.maxX - 8 {
                targetX = settingsRect.maxX + gap
                targetY = max(visible.minY + 12, settingsRect.minY)
            } else if settingsRect.minX - gap - size.width >= visible.minX + 8 {
                targetX = settingsRect.minX - gap - size.width
                targetY = max(visible.minY + 12, settingsRect.minY)
            } else {
                // Keep comfortably anchored at the bottom-center of the System Settings window.
                targetX = min(max(visible.minX + 12, targetX), visible.maxX - size.width - 12)
                targetY = visible.minY + 16
            }
        } else {
            targetX = min(max(visible.minX + 12, targetX), visible.maxX - size.width - 12)
        }

        let targetFrame = CGRect(x: targetX.rounded(), y: targetY.rounded(), width: size.width, height: size.height)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(targetFrame, display: true)
        }
        orderFrontRegardless()
        return true
    }

    private static func systemSettingsAppKitFrame() -> CGRect? {
        let settingsApps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        guard !settingsApps.isEmpty else { return nil }
        let pids = Set(settingsApps.map(\.processIdentifier))
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height

        var bestRect: CGRect?
        var bestArea: CGFloat = 0

        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let w = bounds["Width"], let h = bounds["Height"],
                  w >= 420, h >= 320
            else { continue }
            let area = w * h
            if area > bestArea {
                bestArea = area
                let appKitY = primaryHeight - (y + h)
                bestRect = CGRect(x: x, y: appKitY, width: w, height: h)
            }
        }
        return bestRect
    }
}

private struct PermissionOnboardingView: View {
    let controller: NotchIslandController
    weak var window: PermissionOnboardingWindow?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("配置系统权限")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("点右侧「前往设置」后本窗口会自动停靠到设置下方，直接拖入即可")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(2)
                }
            }
            .padding(.top, 6)

            VStack(spacing: 8) {
                permissionCardRow(
                    title: "辅助功能",
                    badge: "必需",
                    detail: "发现状态栏图标、原地镜像菜单、系统 HUD 接管",
                    granted: controller.isAccessibilityTrusted
                ) {
                    window?.openSettingsAndAutoDock(
                        urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                    )
                }

                permissionCardRow(
                    title: "屏幕录制与系统音频录制",
                    badge: "推荐",
                    detail: "显示 Stats 实时监控条与像素级壁纸背景融合",
                    granted: controller.hasScreenCapturePermission
                ) {
                    window?.openSettingsAndAutoDock(
                        urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                    )
                }
            }

            DraggableAppChip(
                subtitle: "按住向上拖入系统设置列表中松手即可添加（单击定位访达）",
                compact: false,
                onRevealInFinder: { controller.revealAppInFinder() }
            )
            .frame(height: 44)

            HStack(spacing: 8) {
                Button("重新检测") {
                    controller.refreshEntriesAsync(report: true)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.11), in: .capsule)

                Button("重启生效") {
                    controller.relaunchApp()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.65), in: .capsule)
                .help("勾选「屏幕录制」后需要重启一次刘海灵动岛才会生效")

                Spacer(minLength: 0)

                Button(controller.isAccessibilityTrusted && controller.hasScreenCapturePermission ? "完成" : "稍后配置") {
                    window?.dismissWindow()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .preferredColorScheme(.dark)
    }

    private func permissionCardRow(
        title: String,
        badge: String,
        detail: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(granted ? Color(red: 0.25, green: 0.88, blue: 0.48) : .orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(granted ? Color(red: 0.25, green: 0.88, blue: 0.48) : .orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (granted ? Color(red: 0.25, green: 0.88, blue: 0.48) : Color.orange).opacity(0.16),
                            in: .capsule
                        )
                }
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if granted {
                Text("已授权")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 0.25, green: 0.88, blue: 0.48))
            } else {
                Button("前往设置", action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color.accentColor.opacity(0.75), in: .capsule)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 11))
    }
}
