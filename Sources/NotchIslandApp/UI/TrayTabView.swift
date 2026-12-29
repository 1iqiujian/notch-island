import AppKit
import NotchIslandDomain
import SwiftUI
import UniformTypeIdentifiers

/// Compact status-bar-style icon tray inside Notch Island:
/// pure status icons only (no Launchpad app titles, no heavy cards), tight horizontal strip layout,
/// subtle hover feedback, in-place Mirrored Menus, and right-click pinning to the Rewritten Status Bar.
struct TrayTabView: View {
    private static let columns = 10
    private static let cellSize: CGFloat = 36
    private static let spacing: CGFloat = 6

    let controller: NotchIslandController

    var body: some View {
        if controller.showsPermissionOrSettingsView {
            settingsAndPermissionsView
        } else {
            VStack(spacing: 6) {
                if controller.showsScreenCaptureBanner {
                    screenCaptureBanner
                        .padding(.horizontal, 20)
                }

                if controller.visibleEntries.isEmpty {
                    emptyStateView
                } else {
                    if !controller.drawerLiveStripEntries.isEmpty {
                        liveStripSection
                            .padding(.horizontal, 20)
                    }
                    if !controller.drawerGridEntries.isEmpty {
                        statusIconStripSection
                            .padding(.horizontal, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var emptyStateView: some View {
        HStack(spacing: 8) {
            if controller.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            } else {
                Text("暂无发现的状态栏图标")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.48))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var liveStripSection: some View {
        let entries = controller.drawerLiveStripEntries
        let rows = min(2, entries.count)
        let height = CGFloat(rows) * 28 + CGFloat(max(0, rows - 1)) * 5 + 2
        return ScrollView {
            VStack(spacing: 5) {
                ForEach(entries) { entry in
                    IslandLiveStripRow(entry: entry, controller: controller)
                        .frame(height: 28)
                }
            }
            .padding(.vertical, 1)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: height)
    }

    private var statusIconStripSection: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.fixed(Self.cellSize), spacing: Self.spacing), count: Self.columns),
                spacing: Self.spacing
            ) {
                ForEach(controller.drawerGridEntries) { entry in
                    StatusIconCell(entry: entry, controller: controller)
                        .frame(width: Self.cellSize, height: Self.cellSize)
                }
            }
            .padding(.vertical, 3)
            .onDrop(of: [.plainText], delegate: IslandGridContainerDropDelegate(controller: controller))
        }
        .defaultScrollAnchor(.top)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var screenCaptureBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "record.circle")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.orange)
            Text("授予屏幕录制可显示实时监控条与像素级壁纸背景")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("去授权") { controller.requestScreenCapturePermission() }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.32), in: .capsule)
            Button("重启") { controller.relaunchApp() }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.10), in: .capsule)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.11), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.orange.opacity(0.26), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
    }

    private var settingsAndPermissionsView: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("系统权限")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.58))

                    permissionRow(
                        title: "辅助功能",
                        detail: "必需 · 状态栏图标与 HUD 接管",
                        granted: controller.isAccessibilityTrusted,
                        action: { controller.openAccessibilitySettings() }
                    )
                    permissionRow(
                        title: "屏幕录制",
                        detail: "推荐 · 实时监控条与像素级壁纸融合",
                        granted: controller.hasScreenCapturePermission,
                        action: { controller.requestScreenCapturePermission() }
                    )

                    DraggableAppChip(
                        subtitle: "按住拖进系统设置列表松手添加",
                        compact: false,
                        onRevealInFinder: { controller.revealAppInFinder() }
                    )
                    .frame(height: 38)

                    HStack(spacing: 6) {
                        actionPill("重新检测") { controller.refreshEntriesAsync(report: true) }
                        actionPill("重启生效") { controller.relaunchApp() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6.5) {
                    Text("偏好设置")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.58))

                    settingToggleRow(
                        title: "纯黑顶部隐藏刘海模式",
                        isOn: controller.state.showsLeftBezelBackdrop
                    ) { controller.toggleLeftBezelBackdrop() }

                    settingToggleRow(
                        title: "音量/亮度 HUD 接管",
                        isOn: controller.state.isHUDInterceptionEnabled
                    ) { controller.toggleHUDInterception() }

                    settingToggleRow(
                        title: "自动收录最新系统截图",
                        isOn: controller.state.autoCaptureScreenshots
                    ) { controller.toggleAutoCaptureScreenshots() }

                    settingToggleRow(
                        title: "登录时启动",
                        isOn: controller.isLaunchAtLoginEnabled
                    ) { controller.toggleLaunchAtLogin() }

                    HStack(spacing: 6) {
                        actionPill("刷新背景") { controller.refreshBackdropAsync() }
                        if !controller.state.hiddenIDs.isEmpty {
                            actionPill("恢复 \(controller.state.hiddenIDs.count) 隐藏") {
                                controller.unhideAllEntries()
                            }
                        }
                        actionPill(controller.isOverlayBypassed ? "恢复右栏" : "隐身 ⌥⌘B") {
                            controller.toggleOverlayBypass()
                        }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func permissionRow(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 7) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(granted ? Color(red: 0.25, green: 0.88, blue: 0.48) : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Text(detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if granted {
                Text("已授权")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(red: 0.25, green: 0.88, blue: 0.48))
            } else {
                Button("设置", action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.42), in: .capsule)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 9))
    }

    private func settingToggleRow(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer(minLength: 0)
                Capsule()
                    .fill(isOn ? Color.accentColor : Color.white.opacity(0.18))
                    .frame(width: 26, height: 15)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 11, height: 11)
                            .padding(2)
                    }
                    .animation(.spring(response: 0.22, dampingFraction: 0.85), value: isOn)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5.5)
            .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8.5))
        }
        .buttonStyle(.plain)
    }

    private func actionPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.86))
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.10), in: .capsule)
    }
}

// MARK: - Minimal Icon-Only Status Bar Cell

private struct StatusIconCell: View {
    let entry: StatusEntry
    let controller: NotchIslandController
    @State private var isHovered = false

    var body: some View {
        let badge = controller.notificationBadge(for: entry)
        let isPinnedRight = controller.state.isPinnedToRightBar(entry.id)

        AnchoredStatusEntryButton(entry: entry, controller: controller) {
            ZStack {
                Image(nsImage: controller.icon(for: entry))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .scaleEffect(isHovered ? 1.09 : 1.0)
                    .animation(.spring(response: 0.22, dampingFraction: 0.65), value: isHovered)

                if let text = badge.displayText {
                    Text(text.isEmpty ? " " : text)
                        .font(.system(size: 8.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: text.isEmpty ? 7 : 14, minHeight: text.isEmpty ? 7 : 14)
                        .padding(.horizontal, text.isEmpty ? 0 : 2.5)
                        .background(Color(red: 0.96, green: 0.24, blue: 0.21), in: .capsule)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 1)
                        .padding(.trailing, 1)
                }

                if isPinnedRight {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 4, height: 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 1.5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isHovered ? Color.white.opacity(0.14) : Color.clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .onHover { isHovered = $0 }
        .onDrag {
            controller.beginGridDrag(entry.id)
            return IslandGridReorderDropDelegate.provider(for: entry.id)
        }
        .onDrop(of: [.plainText], delegate: IslandGridReorderDropDelegate(destination: entry.id, controller: controller))
    }
}

private struct IslandLiveStripRow: View {
    let entry: StatusEntry
    let controller: NotchIslandController
    @State private var isHovered = false

    var body: some View {
        let image = controller.liveStripImages[entry.id]
        AnchoredStatusEntryButton(entry: entry, controller: controller) {
            HStack(spacing: 8) {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(maxWidth: min(image.size.width, NotchWindowLayout.expandedWidth - 88), maxHeight: 22)
                } else {
                    Image(nsImage: controller.icon(for: entry))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                    Text(entry.appName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                }
                Spacer(minLength: 0)
                if controller.state.isPinnedToRightBar(entry.id) {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isHovered ? Color.white.opacity(0.11) : Color.white.opacity(0.05), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .onHover { isHovered = $0 }
    }
}

// MARK: - Smooth Move-Only Reorder Drop Delegates

private struct IslandGridReorderDropDelegate: DropDelegate {
    let destination: StatusEntryID
    let controller: NotchIslandController

    static func provider(for id: StatusEntryID) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(id.rawValue.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    func validateDrop(info: DropInfo) -> Bool {
        controller.isGridDragging && info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.2)
        withAnimation(motion) {
            controller.moveGridDrag(to: destination)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) {
        controller.persistGridDrag()
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        controller.finishGridDrag()
        return true
    }
}

private struct IslandGridContainerDropDelegate: DropDelegate {
    let controller: NotchIslandController

    func validateDrop(info: DropInfo) -> Bool {
        controller.isGridDragging && info.hasItemsConforming(to: [.plainText])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        controller.finishGridDrag()
        return true
    }
}

// MARK: - Shared Entry Button + In-Place Mirrored Menu & Context Menu Anchor

struct AnchoredStatusEntryButton<Label: View>: View {
    let entry: StatusEntry
    let controller: NotchIslandController
    @ViewBuilder let label: () -> Label
    @State private var anchor = StatusEntryAnchor()

    var body: some View {
        Button {
            controller.handleEntryPrimaryClick(
                entry,
                anchorView: anchor.view,
                anchorRect: anchor.view?.bounds ?? .zero,
                optionPressed: NSEvent.modifierFlags.contains(.option)
            )
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .overlay { StatusEntryMenuBridge(entry: entry, controller: controller, anchor: anchor) }
        .help(entry.tooltipText)
    }
}

private final class StatusEntryAnchor {
    weak var view: NSView?
}

private struct StatusEntryMenuBridge: NSViewRepresentable {
    let entry: StatusEntry
    let controller: NotchIslandController
    let anchor: StatusEntryAnchor

    func makeNSView(context: Context) -> StatusEntryMenuTarget {
        let view = StatusEntryMenuTarget(entry: entry, controller: controller)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: StatusEntryMenuTarget, context: Context) {
        view.entry = entry
        anchor.view = view
    }
}

private final class StatusEntryMenuTarget: NSView {
    var entry: StatusEntry
    private weak var controller: NotchIslandController?

    init(entry: StatusEntry, controller: NotchIslandController) {
        self.entry = entry
        self.controller = controller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("StatusEntryMenuTarget is created in code") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContext = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return isContext ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller else { return nil }
        let menu = NSMenu()
        let isPinned = controller.state.isPinnedToRightBar(entry.id)
        menu.addItem(command(isPinned ? "取消钉选到右栏" : "钉选到右栏（最多 2 项）", #selector(togglePinnedRightBar)))
        menu.addItem(command(controller.state.isLiveStrip(entry) ? "恢复普通图标" : "设为实时状态条", #selector(toggleLiveStrip)))
        let isMuted = controller.state.isBadgeMuted(entry.id)
        menu.addItem(command(isMuted ? "恢复此应用红点通知" : "忽略此应用红点通知", #selector(toggleBadgeMuted)))
        menu.addItem(command("隐藏此图标", #selector(hideEntry)))
        if !entry.isOccludedByNotch {
            menu.addItem(command("右键点击原图标 (⌥点击)", #selector(forwardRightClick)))
        }
        menu.addItem(.separator())
        menu.addItem(command("退出 \(entry.appName)", #selector(quitApp)))
        return menu
    }

    private func command(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func togglePinnedRightBar() { controller?.togglePinnedToRightBar(for: entry) }
    @objc private func toggleLiveStrip() { controller?.toggleLiveStrip(for: entry) }
    @objc private func toggleBadgeMuted() { controller?.toggleBadgeMuted(for: entry) }
    @objc private func hideEntry() { controller?.hideEntry(entry) }
    @objc private func forwardRightClick() { controller?.forwardRightClick(for: entry) }
    @objc private func quitApp() { controller?.quitOwningApp(for: entry) }
}
