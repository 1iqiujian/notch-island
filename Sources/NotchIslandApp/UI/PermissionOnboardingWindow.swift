import AppKit
import CoreGraphics
import SwiftUI

/// Standalone floating Permission Onboarding window shown automatically at launch when
/// Accessibility permission is missing, and also accessible anytime to enable Screen Recording
/// for real macOS status bar icons (on-demand single-frame capture, 0% idle recording).
/// Clicking「前往设置」opens the corresponding System Settings pane and smoothly docks this
/// window directly beneath it so the user can drag `NotchIsland.app` straight up into the list.
final class PermissionOnboardingWindow: NSPanel, NSWindowDelegate {
    private static let panelSize = CGSize(width: 420, height: 316)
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
        title = "刘海灵动岛 · 系统权限配置"
        delegate = self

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
    }

    func dismissWindow() {
        close()
    }

    func windowWillClose(_ notification: Notification) {
        dockTask?.cancel()
        dockTask = nil
        controller?.permissionWindowDidClose(self)
    }

    func openSettingsAndAutoDock(urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
        dockTask?.cancel()
        dockTask = Task { [weak self] in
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

        var targetX = settingsRect.midX - size.width * 0.5
        var targetY = settingsRect.minY - gap - size.height

        if targetY < visible.minY + 8 {
            if settingsRect.maxX + gap + size.width <= visible.maxX - 8 {
                targetX = settingsRect.maxX + gap
                targetY = max(visible.minY + 12, settingsRect.minY)
            } else if settingsRect.minX - gap - size.width >= visible.minX + 8 {
                targetX = settingsRect.minX - gap - size.width
                targetY = max(visible.minY + 12, settingsRect.minY)
            } else {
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
    weak var controller: NotchIslandController?
    weak var window: PermissionOnboardingWindow?

    var body: some View {
        let isAXTrusted = controller?.isAccessibilityTrusted == true
        let isScreenTrusted = controller?.isScreenCaptureTrusted == true
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("配置系统权限")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("辅助功能用于操控托盘，屏幕录制用于还原真实状态栏图标")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            .padding(.top, 4)

            permissionRow(
                title: "辅助功能（必需）",
                subtitle: "收纳管理状态栏图标、原位左右键与音量/亮度 HUD",
                granted: isAXTrusted
            ) {
                window?.openSettingsAndAutoDock(
                    urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                )
            }

            permissionRow(
                title: "屏幕录制（真实图标）",
                subtitle: "仅展开时按需抓取真实图标与开关态，收起零录制；授权后需重开生效",
                granted: isScreenTrusted
            ) {
                window?.openSettingsAndAutoDock(
                    urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                )
            }

            DraggableAppChip(
                subtitle: "点「前往设置」后窗口会自动停靠到下方，按住往上拖入列表松手即可",
                compact: false,
                onRevealInFinder: { controller?.revealAppInFinder() }
            )
            .frame(height: 44)

            HStack(spacing: 8) {
                Button("重新检测") {
                    controller?.refreshEntriesAsync()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.11), in: .capsule)

                Spacer(minLength: 0)

                Button(isAXTrusted && isScreenTrusted ? "完成" : "稍后配置") {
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

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 9) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(granted ? Color(red: 0.25, green: 0.88, blue: 0.48) : .orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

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
        .padding(.vertical, 9)
        .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 11))
    }
}
