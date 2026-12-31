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
                    TasksTabView(controller: controller)
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            // Pure #000000 across the top hardware-notch zone transitioning softly into subtle
            // obsidian elevation below so the expanded drawer never melts into dark-mode windows.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .clear, location: 0.22),
                    .init(color: Color.white.opacity(0.032), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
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
                                if controller.taskStore.needsAttentionCount > 0 {
                                    Text("\(controller.taskStore.needsAttentionCount)")
                                        .font(.system(size: 9, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 0.5)
                                        .background(Color(red: 1.0, green: 0.62, blue: 0.04), in: .capsule)
                                } else if controller.taskStore.activeRunningCount > 0 {
                                    Circle()
                                        .fill(Color(red: 0.32, green: 0.65, blue: 1.0))
                                        .frame(width: 5.5, height: 5.5)
                                }
                            }
                        }
                        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.55))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(isSelected ? Color.white.opacity(0.15) : Color.clear, in: .capsule)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06), in: .capsule)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                if activeTab == .tray && !controller.isSettingsExpanded && controller.canEnterTrayManageMode {
                    headerIconButton(
                        "checklist",
                        help: controller.isTrayManageMode ? "退出管理模式" : "多选管理图标（静音 / 隐藏 / 退出）",
                        active: controller.isTrayManageMode
                    ) { controller.toggleTrayManageMode() }
                }

                headerIconButton(
                    controller.state.isDrawerPinned ? "pin.fill" : "pin",
                    help: controller.state.isDrawerPinned ? "取消钉住" : "钉住抽屉保持展开",
                    active: controller.state.isDrawerPinned
                ) { controller.toggleDrawerPinned() }

                Button {
                    controller.refreshEntriesAsync(resetLearnedMenus: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(controller.isRefreshing ? Color.white.opacity(0.95) : Color.white.opacity(0.72))
                        .symbolEffect(.rotate, options: .repeating, isActive: controller.isRefreshing)
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.07), in: .circle)
                }
                .buttonStyle(.plain)
                .help(controller.isRefreshing ? "正在同步状态栏图标…" : "刷新状态栏图标")

                headerIconButton(
                    "gearshape",
                    help: "偏好设置",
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
}

enum BubbleSlotKind: Equatable {
    case hud(HUDEvent)
    case task(TaskRecord)
    case unread(UnreadAppBubbleItem)
    case overflow(Int)
}

struct BubbleSlotRenderModel: Equatable {
    let kind: BubbleSlotKind
    let stackHiddenCount: Int
    let showCloseButton: Bool
    let isCloseHovered: Bool

    static let placeholder = BubbleSlotRenderModel(
        kind: .overflow(0),
        stackHiddenCount: 0,
        showCloseButton: false,
        isCloseHovered: false
    )
}

/// Content rendered inside an individual pure-black liquid bubble pill beneath the physical notch.
struct BubbleSlotContentView: View {
    let controller: NotchIslandController
    let model: BubbleSlotRenderModel

    var body: some View {
        Group {
            switch model.kind {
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

            case .task(let record):
                HStack(spacing: 5.5) {
                    switch record.status {
                    case .needsAttention:
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.62, blue: 0.04))
                    case .failed:
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.27, blue: 0.23))
                    case .completed:
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.19, green: 0.82, blue: 0.35))
                    case .running:
                        Circle()
                            .fill(Color(red: 0.32, green: 0.65, blue: 1.0))
                            .frame(width: 7, height: 7)
                    }

                    Text(record.compactBubbleText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if model.stackHiddenCount > 0 {
                        stackCountPill(model.stackHiddenCount)
                    }

                    if model.showCloseButton {
                        closeGlyphButton(hovered: model.isCloseHovered)
                    }
                }
                .frame(maxWidth: .infinity, alignment: model.stackHiddenCount > 0 ? .leading : .center)
                .padding(.leading, 9)
                .padding(.trailing, (model.showCloseButton || model.stackHiddenCount > 0) ? 6 : 9)
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: model.showCloseButton)

            case .unread(let app):
                HStack(spacing: 5) {
                    if let appIcon = controller.icon(forEntryID: app.entryID) {
                        Image(nsImage: appIcon)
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

                    if let text = app.badge.displayText, !text.isEmpty {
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

                    if model.stackHiddenCount > 0 {
                        stackCountPill(model.stackHiddenCount)
                    }

                    if model.showCloseButton {
                        closeGlyphButton(hovered: model.isCloseHovered)
                    }
                }
                .frame(maxWidth: .infinity, alignment: model.stackHiddenCount > 0 ? .leading : .center)
                .padding(.leading, 8)
                .padding(.trailing, (model.showCloseButton || model.stackHiddenCount > 0) ? 6 : 8)
                .animation(.spring(response: 0.22, dampingFraction: 0.8), value: model.showCloseButton)

            case .overflow(let count):
                if count > 0 {
                    Text("+\(count)")
                        .font(.system(size: 10.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 8)
                } else {
                    Color.clear
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                if let auraColor = taskAuraColor {
                    RadialGradient(
                        colors: [auraColor.opacity(0.22), .clear],
                        center: UnitPoint(x: 0.18, y: 0.5),
                        startRadius: 1,
                        endRadius: 36
                    )
                }
                LinearGradient(
                    colors: [Color.white.opacity(0.085), .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.52)
                )
            }
            .clipShape(Capsule())
        }
        .preferredColorScheme(.dark)
    }

    private func closeGlyphButton(hovered: Bool) -> some View {
        Image(systemName: "xmark")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(hovered ? Color.white : Color.white.opacity(0.75))
            .frame(width: 15, height: 15)
            .background(
                Color.white.opacity(hovered ? 0.34 : 0.15),
                in: .circle
            )
            .transition(.scale(scale: 0.7).combined(with: .opacity))
    }

    private func stackCountPill(_ count: Int) -> some View {
        Text("+\(count)")
            .font(.system(size: 9.5, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.white.opacity(0.16), in: .capsule)
    }

    private var taskAuraColor: Color? {
        guard case .task(let record) = model.kind else { return nil }
        switch record.status {
        case .needsAttention: return Color(red: 1.0, green: 0.64, blue: 0.08)
        case .failed: return Color(red: 1.0, green: 0.29, blue: 0.25)
        case .completed: return Color(red: 0.19, green: 0.85, blue: 0.36)
        case .running: return nil
        }
    }
}
