import AppKit
import NotchIslandDomain
import SwiftUI

struct RightStatusBarView: View {
    let controller: NotchIslandController

    private var isDarkBackdrop: Bool {
        controller.state.showsLeftBezelBackdrop || controller.rightBarBackdropTone.isDarkBackdrop
    }

    private var primaryInk: Color {
        isDarkBackdrop ? Color.white.opacity(0.94) : Color.black.opacity(0.86)
    }

    private var mutedInk: Color {
        isDarkBackdrop ? Color.white.opacity(0.45) : Color.black.opacity(0.38)
    }

    private var hoverFill: Color {
        isDarkBackdrop ? Color.white.opacity(0.16) : Color.black.opacity(0.08)
    }

    private var pillFill: Color {
        isDarkBackdrop ? Color.white.opacity(0.16) : Color.black.opacity(0.09)
    }

    private var dividerColor: Color {
        isDarkBackdrop ? Color.white.opacity(0.22) : Color.black.opacity(0.16)
    }

    private var inkShadow: Color {
        isDarkBackdrop ? Color.black.opacity(0.30) : Color.clear
    }

    var body: some View {
        ZStack {
            backdropLayer
            RightBarContextMenuBridge(controller: controller)

            HStack(spacing: 3) {
                Spacer(minLength: 6)

                // Up to 4 user-pinned third-party FloatBar entries (auto-trimmed Live Strip or compact icon).
                if !controller.pinnedRightBarEntries.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(controller.pinnedRightBarEntries) { entry in
                            PinnedRightBarItemView(entry: entry, controller: controller, hoverFill: hoverFill)
                        }
                    }

                    Rectangle()
                        .fill(dividerColor)
                        .frame(width: 1, height: 12)
                        .padding(.horizontal, 4)
                }

                // Compact rewritten system widgets matching native macOS left-bar ink & optical weight.
                RightBarSystemPill(hoverFill: hoverFill, help: "切换输入法（⌥点击打开键盘设置）") { option in
                    controller.handleSystemWidgetClick(.inputSource, optionPressed: option)
                } content: {
                    Text(controller.systemStatus.inputSourceLabel)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(pillFill, in: .rect(cornerRadius: 4.5))
                }

                RightBarSystemPill(hoverFill: hoverFill, help: "Wi-Fi（点击打开系统面板，⌥点击打开网络设置）") { option in
                    controller.handleSystemWidgetClick(.wifi, optionPressed: option)
                } content: {
                    Image(
                        systemName: wifiSymbol,
                        variableValue: controller.systemStatus.isWiFiConnected
                            ? Double(controller.systemStatus.wifiSignalBars) / 3.0
                            : nil
                    )
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(
                        controller.systemStatus.isWiFiPoweredOn && controller.systemStatus.isWiFiConnected
                            ? primaryInk
                            : mutedInk
                    )
                    .shadow(color: inkShadow, radius: 0.8, y: 0.5)
                }

                if let pct = controller.systemStatus.batteryPercentage {
                    RightBarSystemPill(hoverFill: hoverFill, help: "电池 \(pct)%（点击打开系统面板，⌥点击打开电池设置）") { option in
                        controller.handleSystemWidgetClick(.battery, optionPressed: option)
                    } content: {
                        HStack(spacing: 3.5) {
                            Text("\(pct)%")
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(primaryInk)
                                .shadow(color: inkShadow, radius: 0.8, y: 0.5)
                            Image(systemName: batterySymbol(percentage: pct))
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(batteryTint(percentage: pct))
                                .shadow(color: inkShadow, radius: 0.8, y: 0.5)
                        }
                    }
                }

                RightBarSystemPill(hoverFill: hoverFill, help: "控制中心（点击打开原生控制中心）") { option in
                    controller.handleSystemWidgetClick(.controlCenter, optionPressed: option)
                } content: {
                    Image(systemName: "switch.2")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(primaryInk)
                        .shadow(color: inkShadow, radius: 0.8, y: 0.5)
                }

                RightBarSystemPill(hoverFill: hoverFill, help: "时钟与通知中心（点击打开通知中心）") { option in
                    controller.handleSystemWidgetClick(.clock, optionPressed: option)
                } content: {
                    Text(controller.systemStatus.clockText)
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(primaryInk)
                        .shadow(color: inkShadow, radius: 0.8, y: 0.5)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 10)
            // Shift the right cluster cleanly left by 28pt so macOS 26's system purple Screen Recording dot
            // has dedicated space at the far-right corner and never overlaps the clock minutes.
            .padding(.trailing, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var backdropLayer: some View {
        if controller.state.showsLeftBezelBackdrop {
            Color.black
        } else if let backdrop = controller.rightBarBackdropImage {
            Image(nsImage: backdrop)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            Color(nsColor: controller.rightBarFallbackColor)
        }
    }

    private var wifiSymbol: String {
        guard controller.systemStatus.isWiFiPoweredOn else { return "wifi.slash" }
        guard controller.systemStatus.isWiFiConnected else { return "wifi.exclamationmark" }
        return "wifi"
    }

    private func batterySymbol(percentage: Int) -> String {
        if controller.systemStatus.isBatteryCharging {
            return "battery.100percent.bolt"
        }
        switch percentage {
        case 88...100: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 15..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func batteryTint(percentage: Int) -> Color {
        if controller.systemStatus.isBatteryCharging {
            return isDarkBackdrop
                ? Color(red: 0.25, green: 0.88, blue: 0.48)
                : Color(red: 0.12, green: 0.64, blue: 0.30)
        }
        if percentage <= 20 {
            return Color(red: 0.94, green: 0.25, blue: 0.22)
        }
        return primaryInk
    }
}

private struct RightBarSystemPill<Content: View>: View {
    let hoverFill: Color
    let help: String
    let action: (_ optionPressed: Bool) -> Void
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        Button {
            action(NSEvent.modifierFlags.contains(.option))
        } label: {
            content()
                .padding(.horizontal, 5.5)
                .frame(height: 22)
                .background(isHovered ? hoverFill : Color.clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
    }
}

private struct PinnedRightBarItemView: View {
    let entry: StatusEntry
    let controller: NotchIslandController
    let hoverFill: Color
    @State private var isHovered = false

    var body: some View {
        let isLive = controller.state.isLiveStrip(entry)
        let liveImage = isLive ? controller.liveStripImages[entry.id] : nil
        let badge = controller.notificationBadge(for: entry)

        AnchoredStatusEntryButton(entry: entry, controller: controller) {
            Group {
                if let liveImage {
                    let renderHeight: CGFloat = 25
                    let aspect = liveImage.size.height > 0 ? (liveImage.size.width / liveImage.size.height) : 4
                    let renderWidth = min(max(24, (renderHeight * aspect).rounded()), 210)
                    Image(nsImage: liveImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: renderWidth, height: renderHeight)
                        .padding(.horizontal, 3)
                } else {
                    ZStack(alignment: .topTrailing) {
                        Image(nsImage: controller.icon(for: entry))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 18, height: 18)
                        if badge != .none {
                            Circle()
                                .fill(Color(red: 0.96, green: 0.24, blue: 0.21))
                                .frame(width: 6.5, height: 6.5)
                                .offset(x: 2, y: -1)
                        }
                    }
                    .padding(.horizontal, 5)
                }
            }
            .frame(height: 22)
            .background(isHovered ? hoverFill : Color.clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect(cornerRadius: 6))
        }
        .onHover { isHovered = $0 }
    }
}

/// Right-click quick menu attached to empty space on the Rewritten Status Bar.
private struct RightBarContextMenuBridge: NSViewRepresentable {
    let controller: NotchIslandController

    func makeNSView(context: Context) -> RightBarMenuView {
        RightBarMenuView(controller: controller)
    }

    func updateNSView(_ nsView: RightBarMenuView, context: Context) {}
}

private final class RightBarMenuView: NSView {
    private weak var controller: NotchIslandController?

    init(controller: NotchIslandController) {
        self.controller = controller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RightBarMenuView is created in code") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContext = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return isContext ? super.hitTest(point) : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller else { return nil }
        let menu = NSMenu()
        menu.addItem(item("展开灵动岛", #selector(toggleIsland)))
        menu.addItem(item("刷新壁纸背景匹配", #selector(refreshBackdrop)))
        menu.addItem(item("系统权限配置窗口…", #selector(openPermissions)))
        menu.addItem(item("偏好设置…", #selector(openSettings)))
        menu.addItem(.separator())

        let backdrop = item("纯黑顶部隐藏刘海模式", #selector(toggleBackdrop))
        backdrop.state = controller.state.showsLeftBezelBackdrop ? .on : .off
        menu.addItem(backdrop)

        let hud = item("刘海音量/亮度 HUD 接管", #selector(toggleHUD))
        hud.state = controller.state.isHUDInterceptionEnabled ? .on : .off
        menu.addItem(hud)

        let screenshots = item("最新截图自动入暂存架", #selector(toggleScreenshots))
        screenshots.state = controller.state.autoCaptureScreenshots ? .on : .off
        menu.addItem(screenshots)

        let login = item("登录时启动", #selector(toggleLogin))
        login.state = controller.isLaunchAtLoginEnabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(item("临时隐藏覆盖层 (⌥⌘B)", #selector(toggleBypass)))
        menu.addItem(item("退出刘海灵动岛", #selector(quit)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func toggleIsland() { controller?.toggleExpanded() }
    @objc private func refreshBackdrop() { controller?.refreshBackdropAsync() }
    @objc private func openPermissions() { controller?.presentPermissionOnboarding() }
    @objc private func openSettings() { controller?.openSettingsPanel() }
    @objc private func toggleBackdrop() { controller?.toggleLeftBezelBackdrop() }
    @objc private func toggleHUD() { controller?.toggleHUDInterception() }
    @objc private func toggleScreenshots() { controller?.toggleAutoCaptureScreenshots() }
    @objc private func toggleLogin() { controller?.toggleLaunchAtLogin() }
    @objc private func toggleBypass() { controller?.toggleOverlayBypass() }
    @objc private func quit() { controller?.quitApp() }
}
