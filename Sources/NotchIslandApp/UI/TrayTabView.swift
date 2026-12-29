import AppKit
import NotchIslandDomain
import SwiftUI
import UniformTypeIdentifiers

/// Unified status-bar-style tray inside Notch Island:
/// ordinary icons, badge icons, and auto-trimmed Live Strips (such as Stats) all share the exact
/// same 36pt-tall status slot inside one wrapping horizontal flow—pure status items, zero App Center chrome.
struct TrayTabView: View {
    static let slotHeight: CGFloat = 36
    static let horizontalSpacing: CGFloat = 6
    static let verticalSpacing: CGFloat = 6

    let controller: NotchIslandController

    var body: some View {
        if controller.isSettingsExpanded {
            preferencesView
        } else if !controller.isAccessibilityTrusted {
            missingAccessibilityHintView
        } else if controller.visibleEntries.isEmpty {
            emptyStateView
        } else {
            ScrollView {
                StatusItemFlowLayout(
                    horizontalSpacing: Self.horizontalSpacing,
                    verticalSpacing: Self.verticalSpacing
                ) {
                    ForEach(controller.visibleEntries) { entry in
                        UnifiedStatusSlotCell(entry: entry, controller: controller)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
                .onDrop(of: [.plainText], delegate: IslandGridContainerDropDelegate(controller: controller))
            }
            .defaultScrollAnchor(.top)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var missingAccessibilityHintView: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 13))
                .foregroundStyle(.orange)
            Text("需要授予「辅助功能」权限以显示状态栏图标")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
            Spacer(minLength: 0)
            Button("打开权限弹窗") {
                controller.presentPermissionOnboarding()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(Color.accentColor.opacity(0.5), in: .capsule)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    /// Clean preferences-only panel (permissions live in the dedicated standalone onboarding window).
    private var preferencesView: some View {
        VStack(spacing: 7) {
            HStack(spacing: 10) {
                VStack(spacing: 6.5) {
                    settingToggleRow(
                        title: "纯黑顶部隐藏刘海模式",
                        isOn: controller.state.showsLeftBezelBackdrop
                    ) { controller.toggleLeftBezelBackdrop() }

                    settingToggleRow(
                        title: "音量/亮度 HUD 接管",
                        isOn: controller.state.isHUDInterceptionEnabled
                    ) { controller.toggleHUDInterception() }
                }

                VStack(spacing: 6.5) {
                    settingToggleRow(
                        title: "自动收录最新系统截图",
                        isOn: controller.state.autoCaptureScreenshots
                    ) { controller.toggleAutoCaptureScreenshots() }

                    settingToggleRow(
                        title: "登录时启动",
                        isOn: controller.isLaunchAtLoginEnabled
                    ) { controller.toggleLaunchAtLogin() }
                }
            }

            HStack(spacing: 6) {
                actionPill("权限配置弹窗…") { controller.presentPermissionOnboarding() }
                actionPill("刷新壁纸背景") { controller.refreshBackdropAsync() }
                if !controller.state.hiddenIDs.isEmpty {
                    actionPill("恢复 \(controller.state.hiddenIDs.count) 个隐藏图标") {
                        controller.unhideAllEntries()
                    }
                }
                Spacer(minLength: 0)
                actionPill(controller.isOverlayBypassed ? "恢复右栏" : "临时隐身 ⌥⌘B") {
                    controller.toggleOverlayBypass()
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func settingToggleRow(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                Spacer(minLength: 8)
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
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 9))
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

// MARK: - Unified Wrapping Flow Layout (Icons, Capsules, Live Strips as One Status Row Family)

struct StatusItemFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 428
        var cursorX: CGFloat = 0
        var cursorY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > 0 && cursorX + size.width > maxWidth {
                cursorX = 0
                cursorY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            cursorX += size.width
            usedWidth = max(usedWidth, cursorX)
            cursorX += horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: cursorY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var cursorX = bounds.minX
        var cursorY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > bounds.minX && cursorX + size.width > bounds.maxX + 0.5 {
                cursorX = bounds.minX
                cursorY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: cursorX, y: cursorY + (max(rowHeight, size.height) - size.height) * 0.5),
                proposal: ProposedViewSize(size)
            )
            cursorX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Unified Status Slot Cell (Icon, Badge Capsule, or Tight Live Strip)

private struct UnifiedStatusSlotCell: View {
    let entry: StatusEntry
    let controller: NotchIslandController
    @State private var isHovered = false

    var body: some View {
        let isLive = controller.state.isLiveStrip(entry)
        let liveImage = isLive ? controller.liveStripImages[entry.id] : nil
        let badge = controller.notificationBadge(for: entry)
        let isPinnedRight = controller.state.isPinnedToRightBar(entry.id)

        AnchoredStatusEntryButton(entry: entry, controller: controller) {
            ZStack {
                if let liveImage {
                    let renderHeight: CGFloat = 26
                    let aspect = liveImage.size.height > 0 ? (liveImage.size.width / liveImage.size.height) : 4
                    let renderWidth = min(max(36, (renderHeight * aspect).rounded()), 240)
                    Image(nsImage: liveImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: renderWidth, height: renderHeight)
                        .padding(.horizontal, 8)
                } else {
                    Image(nsImage: controller.icon(for: entry))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 24, height: 24)
                        .scaleEffect(isHovered ? 1.09 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.65), value: isHovered)
                        .frame(width: TrayTabView.slotHeight)
                }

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
            .frame(height: TrayTabView.slotHeight)
            .background(slotBackground(isLive: liveImage != nil), in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .onHover { isHovered = $0 }
        .onDrag {
            controller.beginGridDrag(entry.id)
            return IslandGridReorderDropDelegate.provider(for: entry.id)
        }
        .onDrop(of: [.plainText], delegate: IslandGridReorderDropDelegate(destination: entry.id, controller: controller))
    }

    private func slotBackground(isLive: Bool) -> Color {
        if isHovered { return Color.white.opacity(0.14) }
        return isLive ? Color.white.opacity(0.065) : Color.clear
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
        menu.addItem(command(
            isPinned ? "取消钉选到右栏" : "钉选到右栏（最多 \(NotchIslandState.maxPinnedRightBarItems) 项）",
            #selector(togglePinnedRightBar)
        ))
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
