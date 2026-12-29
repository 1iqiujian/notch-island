import AppKit
import NotchIslandDomain
import SwiftUI

struct NotchIslandView: View {
    let controller: NotchIslandController

    private var barHeight: CGFloat { CGFloat(controller.activeDisplay.barHeight) }
    private var notchWidth: CGFloat { CGFloat(controller.activeDisplay.notchWidth) }

    private var islandWidth: CGFloat {
        switch controller.islandState {
        case .collapsed:
            notchWidth + 20
        case .compactActivity(.hud):
            notchWidth + 184
        case .compactActivity(.unread):
            notchWidth + 124
        case .expanded:
            NotchWindowLayout.expandedWidth
        }
    }

    private var islandHeight: CGFloat {
        switch controller.islandState {
        case .collapsed, .compactActivity:
            barHeight
        case .expanded:
            controller.preferredDrawerHeight
        }
    }

    private var topRadius: CGFloat {
        controller.islandState.isExpanded ? 16 : 9
    }

    private var bottomRadius: CGFloat {
        controller.islandState.isExpanded ? 24 : 11
    }

    private var springMotion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeInOut(duration: 0.16)
            : .spring(response: 0.34, dampingFraction: 0.86)
    }

    var body: some View {
        let shape = NotchShape(topCornerRadius: topRadius, bottomCornerRadius: bottomRadius)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .overlay {
                        if controller.islandState != .collapsed || !controller.activeDisplay.hasPhysicalNotch {
                            shape.stroke(
                                controller.isDragHoveringNotch
                                    ? Color.accentColor.opacity(0.75)
                                    : Color.white.opacity(controller.islandState.isExpanded ? 0.12 : 0.08),
                                lineWidth: controller.isDragHoveringNotch ? 1.5 : 0.75
                            )
                        }
                    }
                    .shadow(
                        color: Color.black.opacity(controller.islandState.isExpanded ? 0.55 : 0),
                        radius: controller.islandState.isExpanded ? 14 : 0,
                        y: controller.islandState.isExpanded ? 6 : 0
                    )

                islandContent
            }
            .frame(width: islandWidth, height: islandHeight, alignment: .top)
            .clipShape(shape)
            .contentShape(shape)
            .onTapGesture {
                if !controller.islandState.isExpanded {
                    if case .compactActivity(.unread) = controller.islandState {
                        controller.handleCompactUnreadClicked()
                    } else {
                        controller.expand(to: .tray)
                    }
                }
            }
            .animation(springMotion, value: controller.islandState)
            .animation(springMotion, value: controller.preferredDrawerHeight)
            .animation(.easeOut(duration: 0.15), value: controller.isDragHoveringNotch)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var islandContent: some View {
        switch controller.islandState {
        case .collapsed:
            collapsedView
        case .compactActivity(let activity):
            compactActivityView(activity)
        case .expanded(let tab):
            expandedDrawerView(tab)
        }
    }

    @ViewBuilder
    private var collapsedView: some View {
        if !controller.activeDisplay.hasPhysicalNotch {
            // Subtle centered pill indicator on external non-notched displays so the trigger stays discoverable.
            Capsule()
                .fill(Color.white.opacity(0.24))
                .frame(width: 30, height: 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func compactActivityView(_ activity: CompactActivity) -> some View {
        switch activity {
        case .hud(let event):
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: event.symbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(event.isMuted ? Color.orange : Color.white)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(width: 68, alignment: .center)
                .padding(.leading, 12)

                Spacer(minLength: notchWidth - 8)

                HStack(spacing: 7) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.18))
                            Capsule()
                                .fill(event.isMuted ? Color.orange : Color.white)
                                .frame(width: max(4, proxy.size.width * CGFloat(event.isMuted ? 0 : event.value)))
                                .animation(.spring(response: 0.2, dampingFraction: 0.9), value: event.value)
                        }
                    }
                    .frame(width: 54, height: 4.5)

                    Text(event.percentageText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.88))
                        .frame(width: 30, alignment: .trailing)
                }
                .padding(.trailing, 14)
            }
            .frame(height: barHeight)

        case .unread(let summary):
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    if let leadID = summary.leadEntryID,
                       let lead = controller.visibleEntries.first(where: { $0.id == leadID })
                    {
                        Image(nsImage: controller.icon(for: lead))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 17, height: 17)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 7, height: 7)
                    }
                }
                .frame(width: 44, alignment: .center)
                .padding(.leading, 12)

                Spacer(minLength: notchWidth - 8)

                HStack(spacing: 5) {
                    Text(summary.totalBadge.displayText ?? "")
                        .font(.system(size: 10.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color(red: 0.96, green: 0.24, blue: 0.21), in: .capsule)
                }
                .frame(width: 46, alignment: .center)
                .padding(.trailing, 12)
            }
            .frame(height: barHeight)
        }
    }

    private func expandedDrawerView(_ activeTab: DrawerTab) -> some View {
        VStack(spacing: 0) {
            // Leave the hardware notch area clear so no text or button sits behind the camera housing.
            if let hud = controller.activeHUDEvent {
                inlineHUDStrip(hud)
                    .frame(height: barHeight)
            } else {
                Color.clear
                    .frame(height: barHeight + 2)
            }

            drawerHeader(activeTab: activeTab)
                .padding(.horizontal, 22)
                .frame(height: 34)

            Group {
                switch activeTab {
                case .tray:
                    TrayTabView(controller: controller)
                case .shelf:
                    ShelfTabView(controller: controller)
                case .tasks:
                    tasksPlaceholderView
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            drawerFooter
                .padding(.horizontal, 24)
                .frame(height: 22)
        }
        .padding(.bottom, 6)
    }

    private func inlineHUDStrip(_ event: HUDEvent) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 24)
            Image(systemName: event.symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(event.isMuted ? Color.orange : Color.white)
            Spacer(minLength: notchWidth + 8)
            Text(event.percentageText)
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.85))
            Spacer(minLength: 24)
        }
    }

    private func drawerHeader(activeTab: DrawerTab) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(DrawerTab.allCases) { tab in
                    let isSelected = activeTab == tab && !controller.isSettingsExpanded
                    Button {
                        controller.selectTab(tab)
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 11, weight: .semibold))
                            if tab == .shelf && !controller.shelfItems.isEmpty {
                                Text("\(controller.shelfItems.count)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.white.opacity(isSelected ? 0.22 : 0.12), in: .capsule)
                            } else if tab == .tasks {
                                Text("M2")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(Color.white.opacity(0.55))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.white.opacity(0.08), in: .capsule)
                            }
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.6))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            isSelected ? Color.white.opacity(0.16) : Color.clear,
                            in: .capsule
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(Color.white.opacity(0.07), in: .capsule)

            Spacer(minLength: 0)

            HStack(spacing: 5) {
                headerIconButton(
                    controller.state.isDrawerPinned ? "pin.fill" : "pin",
                    help: controller.state.isDrawerPinned ? "取消钉住（移出自动收起）" : "钉住抽屉保持展开",
                    active: controller.state.isDrawerPinned
                ) { controller.toggleDrawerPinned() }

                headerIconButton("arrow.clockwise", help: "刷新状态栏项") {
                    controller.refreshEntriesAsync(report: true)
                }

                headerIconButton(
                    "gearshape",
                    help: "偏好设置与权限引导",
                    active: controller.isSettingsExpanded
                ) { controller.toggleSettingsView() }

                headerIconButton("xmark", help: "收起灵动岛 (Esc)") {
                    controller.collapseNow()
                }
            }
        }
    }

    private func headerIconButton(
        _ symbol: String,
        help: String,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.white.opacity(0.76))
                .frame(width: 24, height: 24)
                .background(
                    active ? Color.accentColor.opacity(0.20) : Color.white.opacity(0.08),
                    in: .circle
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var tasksPlaceholderView: some View {
        VStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.45))
            Text("AI 与终端任务胶囊（M2 阶段接入）")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
            Text("将通过本地非阻塞 Unix Socket + notch-ctl CLI 接入 Codex、Claude Code 与构建脚本，支持一键跳回原终端窗口。")
                .font(.system(size: 11))
                .foregroundStyle(Color.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private var drawerFooter: some View {
        HStack(spacing: 8) {
            if let message = controller.statusMessage, !message.isEmpty {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.52))
                    .lineLimit(1)
            } else {
                Text(controller.isOverlayBypassed ? "覆盖层已临时隐身 · 按 ⌥⌘B 恢复" : "右击顶栏可快捷开关 · ⌥⌘B 临时隐身覆盖层")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.36))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if controller.isAccessibilityTrusted {
                Text("\(controller.visibleEntries.count) 应用")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Color.white.opacity(0.38))
            }
        }
    }
}
