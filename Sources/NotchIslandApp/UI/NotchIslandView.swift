import AppKit
import NotchIslandDomain
import SwiftUI

/// SwiftUI interior rendered inside the 120Hz GPU-masked obsidian drawer.
struct NotchDrawerContentView: View {
    let controller: NotchIslandController

    private var barHeight: CGFloat { CGFloat(controller.activeDisplay.barHeight) }
    private var activeTab: DrawerTab { controller.islandState.activeTab ?? .tray }

    var body: some View {
        VStack(spacing: 0) {
            // Keep top clearance clear of the hardware camera housing.
            if let hud = controller.activeHUDEvent {
                inlineHUDStrip(hud)
                    .frame(height: barHeight)
            } else {
                Color.clear
                    .frame(height: barHeight + 2)
            }

            drawerHeader
                .padding(.horizontal, 22)
                .frame(height: 30)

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

            if let message = controller.statusMessage, !message.isEmpty {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.48))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .frame(height: 18)
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
    }

    private func inlineHUDStrip(_ event: HUDEvent) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 24)
            Image(systemName: event.symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(event.isMuted ? Color.orange : Color.white)
            Spacer(minLength: CGFloat(controller.activeDisplay.notchWidth) + 8)
            Text(event.percentageText)
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.85))
            Spacer(minLength: 24)
        }
    }

    private var drawerHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(DrawerTab.allCases) { tab in
                    let isSelected = activeTab == tab && !controller.isSettingsExpanded
                    Button {
                        controller.selectTab(tab)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 10.5, weight: .semibold))
                            if tab == .shelf && !controller.shelfItems.isEmpty {
                                Text("\(controller.shelfItems.count)")
                                    .font(.system(size: 9, weight: .bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 0.5)
                                    .background(Color.white.opacity(isSelected ? 0.24 : 0.12), in: .capsule)
                            } else if tab == .tasks {
                                Text("M2")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Color.white.opacity(0.5))
                                    .padding(.horizontal, 3.5)
                                    .padding(.vertical, 0.5)
                                    .background(Color.white.opacity(0.08), in: .capsule)
                            }
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.55))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(isSelected ? Color.white.opacity(0.15) : Color.clear, in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06), in: .capsule)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                headerIconButton(
                    controller.state.isDrawerPinned ? "pin.fill" : "pin",
                    help: controller.state.isDrawerPinned ? "取消钉住" : "钉住抽屉保持展开",
                    active: controller.state.isDrawerPinned
                ) { controller.toggleDrawerPinned() }

                headerIconButton("arrow.clockwise", help: "刷新状态栏图标") {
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
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.white.opacity(0.72))
                .frame(width: 22, height: 22)
                .background(
                    active ? Color.accentColor.opacity(0.22) : Color.white.opacity(0.07),
                    in: .circle
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var tasksPlaceholderView: some View {
        VStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.45))
            Text("AI 与终端任务胶囊（M2 阶段接入）")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.86))
            Text("将通过本地 Unix Socket + notch-ctl 接入 Codex / Claude Code，并在刘海右侧生出状态胶囊泡泡。")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.white.opacity(0.48))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }
}

/// Content rendered inside the pure-black liquid bubble that buds to the right of the physical notch.
struct BuddingBubbleContentView: View {
    let controller: NotchIslandController

    var body: some View {
        Group {
            switch controller.activeBuddingBubble {
            case .hud(let event):
                HStack(spacing: 7) {
                    Image(systemName: event.symbolName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(event.isMuted ? Color.orange : Color.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 14)

                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.20))
                            Capsule()
                                .fill(event.isMuted ? Color.orange : Color.white)
                                .frame(width: max(3, proxy.size.width * CGFloat(event.isMuted ? 0 : event.value)))
                                .animation(.spring(response: 0.18, dampingFraction: 0.9), value: event.value)
                        }
                    }
                    .frame(width: 48, height: 4)

                    Text(event.percentageText)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.9))
                        .frame(width: 28, alignment: .trailing)
                }
                .padding(.horizontal, 10)

            case .unread(let summary):
                HStack(spacing: 5) {
                    if let leadID = summary.leadEntryID,
                       let lead = controller.visibleEntries.first(where: { $0.id == leadID })
                    {
                        Image(nsImage: controller.icon(for: lead))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 16, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Circle()
                            .fill(Color(red: 0.96, green: 0.24, blue: 0.21))
                            .frame(width: 7, height: 7)
                    }

                    if let text = summary.totalBadge.displayText, !text.isEmpty {
                        Text(text)
                            .font(.system(size: 10.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color(red: 0.96, green: 0.24, blue: 0.21), in: .capsule)
                    } else {
                        Circle()
                            .fill(Color(red: 0.96, green: 0.24, blue: 0.21))
                            .frame(width: 6.5, height: 6.5)
                    }
                }
                .padding(.horizontal, 8)

            case nil:
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
    }
}
