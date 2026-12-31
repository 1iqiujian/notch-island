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
    private static let settingRowHeight: CGFloat = 25
    private static let settingsNoticeHeight: CGFloat = 28
    private static let settingsActionHeight: CGFloat = 22
    private static let settingsSpacing: CGFloat = 5
    private static let settingsVerticalPadding: CGFloat = 5
    static func preferencesHeight(showMonitorMetrics: Bool, showMonitorNotice: Bool = false) -> CGFloat {
        let rows: CGFloat = showMonitorMetrics ? 5 : 4
        let noticeExtra: CGFloat = showMonitorNotice ? (settingsNoticeHeight + settingsSpacing) : 0
        return rows * settingRowHeight + noticeExtra + settingsActionHeight
            + rows * settingsSpacing + 2 * settingsVerticalPadding
    }

    let controller: NotchIslandController
    @State private var isRightBarTargeted = false
    @State private var isIslandZoneTargeted = false

    var body: some View {
        if controller.isSettingsExpanded {
            preferencesView
        } else if !controller.isAccessibilityTrusted {
            missingAccessibilityHintView
        } else if controller.visibleEntries.isEmpty && !(controller.isTrayManageMode && !controller.hiddenEntries.isEmpty) {
            emptyStateView
        } else {
            VStack(spacing: 6) {
                rightBarDropZone

                if let hint = controller.pendingRelaunchHint {
                    relaunchHintBanner(message: hint.message)
                }

                if controller.shouldShowScreenCaptureBanner {
                    screenCaptureHintBanner
                }

                islandTrayZone

                if controller.isTrayManageMode {
                    manageActionBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: controller.isGridDragging) { _, dragging in
                if !dragging {
                    isRightBarTargeted = false
                    isIslandZoneTargeted = false
                }
            }
        }
    }

    /// Top compact strip representing the icons/live strips pinned to the native macOS right menu bar.
    /// Drag icons in/out or reorder freely with live sibling-shifting animation; commit multi-step edits with「应用」.
    private var rightBarDropZone: some View {
        let rightEntries = controller.displayedRightBarEntries
        let hasDraftEdits = controller.hasPendingRightBarEdits

        return HStack(spacing: 6) {
            Text("常驻右栏")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isRightBarTargeted || hasDraftEdits ? Color.accentColor : Color.white.opacity(0.45))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(
                    (isRightBarTargeted || hasDraftEdits ? Color.accentColor.opacity(0.18) : Color.white.opacity(0.06)),
                    in: .capsule
                )

            if rightEntries.isEmpty {
                Text("拖图标到此处常驻右栏")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.white.opacity(isRightBarTargeted ? 0.72 : 0.34))
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(rightEntries) { entry in
                            UnifiedStatusSlotCell(entry: entry, isOnRightBar: true, controller: controller)
                        }
                    }
                    .animation(
                        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                            ? nil
                            : .spring(response: 0.25, dampingFraction: 0.78),
                        value: rightEntries.map(\.id)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if controller.isMovingTopBarEntry {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white.opacity(0.75))
                    Text("应用中")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if hasDraftEdits {
                HStack(spacing: 4) {
                    Button("取消") {
                        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                            ? nil
                            : .spring(response: 0.25, dampingFraction: 0.82)
                        withAnimation(motion) {
                            controller.cancelRightBarEdits()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: .capsule)

                    Button("应用") {
                        controller.applyRightBarEdits()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.85), in: .capsule)
                }
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isRightBarTargeted ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isRightBarTargeted || hasDraftEdits
                        ? Color.accentColor.opacity(isRightBarTargeted ? 0.78 : 0.45)
                        : Color.white.opacity(0.08),
                    lineWidth: isRightBarTargeted ? 1.2 : 0.75
                )
        )
        .padding(.horizontal, 20)
        .onDrop(
            of: [.plainText],
            delegate: RightBarZoneDropDelegate(
                targetEntryID: nil,
                controller: controller,
                isTargeted: $isRightBarTargeted
            )
        )
    }

    private func relaunchHintBanner(message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("重启生效") {
                controller.relaunchAppForPendingHint()
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Color.accentColor.opacity(0.55), in: .capsule)

            Button {
                controller.dismissRelaunchHint()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Color.orange.opacity(0.14), in: .rect(cornerRadius: 8))
        .padding(.horizontal, 20)
    }

    private var screenCaptureHintBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.accentColor)
            Text("授权「屏幕录制」可还原真实状态栏图标与实时开关态")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("去授权") {
                controller.presentPermissionOnboarding()
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Color.accentColor.opacity(0.70), in: .capsule)

            Button {
                controller.dismissScreenCaptureBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8))
        .padding(.horizontal, 20)
    }

    private var islandTrayZone: some View {
        let tuckedEntries = controller.trayGridEntries
        return ScrollView {
            if tuckedEntries.isEmpty {
                Text(controller.isTrayManageMode ? "暂无收纳中的图标" : "拖回此处从右栏收进灵动岛")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(isIslandZoneTargeted ? 0.72 : 0.36))
                    .frame(maxWidth: .infinity, minHeight: Self.slotHeight)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 4)
            } else {
                StatusItemFlowLayout(
                    horizontalSpacing: Self.horizontalSpacing,
                    verticalSpacing: Self.verticalSpacing
                ) {
                    ForEach(tuckedEntries) { entry in
                        UnifiedStatusSlotCell(entry: entry, isOnRightBar: false, controller: controller)
                    }
                }
                .animation(
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                        ? nil
                        : .spring(response: 0.25, dampingFraction: 0.78),
                    value: tuckedEntries.map(\.id)
                )
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
        }
        .defaultScrollAnchor(.top)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isIslandZoneTargeted ? Color.accentColor.opacity(0.55) : Color.clear,
                    lineWidth: 1
                )
                .padding(.horizontal, 16)
                .allowsHitTesting(false)
        )
        .onDrop(
            of: [.plainText],
            delegate: IslandGridContainerDropDelegate(
                controller: controller,
                isTargeted: $isIslandZoneTargeted
            )
        )
    }

    private var manageActionBar: some View {
        let selectedCount = controller.selectedManageEntryIDs.count
        let totalCount = controller.allManageableEntryIDs.count
        let hasSelection = selectedCount > 0

        return HStack(spacing: 5) {
            Text(hasSelection ? "已选 \(selectedCount)" : "点击多选")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(hasSelection ? 0.90 : 0.56))
                .lineLimit(1)

            if totalCount > 0 {
                Button(selectedCount == totalCount ? "清空" : "全选") {
                    if selectedCount == totalCount {
                        controller.clearManageSelection()
                    } else {
                        controller.selectAllManageEntries()
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.74))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(Color.white.opacity(0.09), in: .capsule)
            }

            Spacer(minLength: 4)

            manageBarPill(
                controller.batchMuteWillMute ? "静音红点" : "恢复红点",
                enabled: hasSelection
            ) {
                controller.batchToggleSelectedBadgeMute()
            }

            manageBarPill(
                controller.batchHideWillHide ? "隐藏" : "恢复显示",
                enabled: hasSelection
            ) {
                controller.batchToggleSelectedHidden()
            }

            manageBarPill(
                "退出",
                enabled: hasSelection,
                destructive: true
            ) {
                controller.batchQuitSelectedEntries()
            }

            Button("完成") {
                controller.exitTrayManageMode()
            }
            .buttonStyle(.plain)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.85), in: .capsule)
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
        .padding(.horizontal, 20)
    }

    private func manageBarPill(
        _ title: String,
        enabled: Bool,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(
                    destructive
                        ? Color(red: 1.0, green: 0.44, blue: 0.40).opacity(enabled ? 0.96 : 0.32)
                        : Color.white.opacity(enabled ? 0.88 : 0.30)
                )
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    destructive
                        ? Color.red.opacity(enabled ? 0.16 : 0.05)
                        : Color.white.opacity(enabled ? 0.11 : 0.04),
                    in: .capsule
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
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
            } else if !controller.hiddenEntries.isEmpty {
                Text("已隐藏 \(controller.hiddenEntries.count) 个状态栏图标")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.white.opacity(0.58))
                Button("管理恢复") {
                    controller.toggleTrayManageMode()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Color.accentColor.opacity(0.6), in: .capsule)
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
        VStack(spacing: Self.settingsSpacing) {
            systemMonitorPlacementRow

            if let notice = controller.systemMonitorSettingsNotice {
                systemMonitorNoticeRow(notice)
            }

            if controller.state.systemMonitorPlacement.isEnabled {
                systemMonitorMetricsRow
            }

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
                actionPill("权限配置弹窗…") { controller.presentPermissionOnboarding() }
                if !controller.state.hiddenIDs.isEmpty {
                    actionPill("恢复 \(controller.state.hiddenIDs.count) 个隐藏图标") {
                        controller.unhideAllEntries()
                    }
                }
                Spacer(minLength: 0)
                actionPill("退出应用") { controller.quitApp() }
            }
            .frame(height: Self.settingsActionHeight)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, Self.settingsVerticalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var systemMonitorPlacementRow: some View {
        HStack(spacing: 8) {
            Text("实时状态胶囊")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                ForEach(SystemMonitorPlacement.allCases) { placement in
                    let active = controller.state.systemMonitorPlacement == placement
                    Button {
                        controller.setSystemMonitorPlacement(placement)
                    } label: {
                        Text(placement.shortTitle)
                            .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.white : Color.white.opacity(0.55))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(active ? Color.accentColor.opacity(0.75) : Color.clear, in: .capsule)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.08), in: .capsule)
        }
        .padding(.horizontal, 9)
        .frame(height: Self.settingRowHeight)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 9))
    }

    private func systemMonitorNoticeRow(_ notice: NotchIslandController.SystemMonitorSettingsNotice) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color(red: 1.0, green: 0.66, blue: 0.19))
            Text(notice.message)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 4)
            if notice.showOrganizeRightBar {
                Button("整理右栏") {
                    controller.openTrayToOrganizeRightBar()
                }
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(Color.accentColor.opacity(0.65), in: .capsule)
                .contentShape(.rect)
            }
            if notice.showSwitchLeft {
                Button("切回左侧") {
                    controller.setSystemMonitorPlacement(.leftOfNotch)
                }
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(Color.white.opacity(0.16), in: .capsule)
                .contentShape(.rect)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: Self.settingsNoticeHeight)
        .background(Color.orange.opacity(0.15), in: .rect(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.75)
        )
    }

    private var systemMonitorMetricsRow: some View {
        HStack(spacing: 6) {
            Text("监控指标")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                ForEach(SystemMonitorMetric.allCases) { metric in
                    let active = controller.state.enabledSystemMonitorMetrics.contains(metric)
                    Button {
                        controller.toggleSystemMonitorMetric(metric)
                    } label: {
                        Text(metric.shortLabel)
                            .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.white.opacity(0.94) : Color.white.opacity(0.45))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background(active ? Color.white.opacity(0.16) : Color.white.opacity(0.04), in: .capsule)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 9)
        .frame(height: Self.settingRowHeight)
        .background(Color.white.opacity(0.045), in: .rect(cornerRadius: 9))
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
            .frame(height: Self.settingRowHeight)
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

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > 0 && cursorX + size.width > maxWidth {
                cursorX = 0
                cursorY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            cursorX += size.width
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

// MARK: - Unified Status Slot Cell (Pure Status Bar Icons & Optional Short AX Text)

private struct UnifiedStatusSlotCell: View {
    let entry: StatusEntry
    let isOnRightBar: Bool
    let controller: NotchIslandController
    @State private var isHovered = false
    @State private var isRightBarCellTargeted = false

    var body: some View {
        // Items already pinned to the native right bar display their own macOS badge natively;
        // only show unread badges on icons tucked inside Notch Island.
        let isManageMode = controller.isTrayManageMode
        let isSelected = isManageMode && controller.selectedManageEntryIDs.contains(entry.id)
        let isHidden = controller.state.hiddenIDs.contains(entry.id)
        let isMuted = controller.state.isBadgeMuted(entry.id)
        let badge = (isOnRightBar || isManageMode) ? .none : controller.notificationBadge(for: entry)
        let isBeingDragged = controller.activeDraggedEntryID == entry.id
        let cellHeight: CGFloat = isOnRightBar ? 30 : TrayTabView.slotHeight
        let capturedIcon = controller.capturedStatusIcon(for: entry)

        AnchoredStatusEntryButton(entry: entry, controller: controller) {
            ZStack {
                if let capturedIcon {
                    let targetHeight: CGFloat = isOnRightBar ? 22 : 24
                    let ratioWidth = capturedIcon.size.height > 0
                        ? (capturedIcon.size.width / capturedIcon.size.height) * targetHeight
                        : targetHeight
                    let displayWidth = min(110, max(24, ratioWidth))
                    Image(nsImage: capturedIcon)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: displayWidth, height: targetHeight)
                        .opacity(isHidden ? 0.42 : 1.0)
                        .scaleEffect(isHovered && !isBeingDragged ? 1.08 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.65), value: isHovered)
                        .padding(.horizontal, 5)
                        .frame(minWidth: cellHeight)
                } else {
                    HStack(spacing: 4) {
                        Image(nsImage: controller.icon(for: entry))
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: isOnRightBar ? 21 : 24, height: isOnRightBar ? 21 : 24)
                            .opacity(isHidden ? 0.42 : 1.0)
                            .scaleEffect(isHovered && !isBeingDragged ? 1.09 : 1.0)
                            .animation(.spring(response: 0.22, dampingFraction: 0.65), value: isHovered)

                        if let text = entry.badgeText, !text.isEmpty {
                            Text(text)
                                .font(.system(size: isOnRightBar ? 10 : 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(isHidden ? 0.42 : 0.86))
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, entry.badgeText == nil ? 0 : 6)
                    .frame(minWidth: cellHeight)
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

                if isManageMode {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(.top, 1)
                            .padding(.trailing, 1)
                    }

                    if isHidden || isMuted {
                        Image(systemName: isHidden ? "eye.slash.fill" : "bell.slash.fill")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(2.5)
                            .background(
                                (isHidden ? Color.white.opacity(0.24) : Color.orange.opacity(0.75)),
                                in: .circle
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(.bottom, 1)
                            .padding(.leading, 1)
                    }
                }
            }
            .frame(height: cellHeight)
            .opacity(isBeingDragged ? 0.28 : 1.0)
            .background(
                (isSelected
                    ? Color.accentColor.opacity(0.24)
                    : (isBeingDragged
                        ? Color.accentColor.opacity(0.18)
                        : (isRightBarCellTargeted ? Color.accentColor.opacity(0.22) : (isHovered ? Color.white.opacity(0.14) : Color.clear)))),
                in: .rect(cornerRadius: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? Color.accentColor.opacity(0.85)
                            : (isBeingDragged ? Color.accentColor.opacity(0.65) : Color.clear),
                        style: isSelected ? StrokeStyle(lineWidth: 1.35) : StrokeStyle(lineWidth: 1, dash: [3, 2])
                    )
            )
            .contentShape(.rect(cornerRadius: 8))
        }
        .onHover { isHovered = $0 }
        .onDrag {
            guard !controller.isTrayManageMode else { return NSItemProvider() }
            controller.beginTrayDrag(entry.id)
            return IslandGridReorderDropDelegate.provider(for: entry.id)
        }
        .onDrop(
            of: [.plainText],
            delegate: isOnRightBar
                ? AnyTrayDropDelegate(RightBarZoneDropDelegate(
                    targetEntryID: entry.id,
                    controller: controller,
                    isTargeted: $isRightBarCellTargeted
                ))
                : AnyTrayDropDelegate(IslandGridReorderDropDelegate(destination: entry.id, controller: controller))
        )
    }
}

// MARK: - Smooth Live-Shifting Cross-Zone & Reorder Drop Delegates

private struct AnyTrayDropDelegate: DropDelegate {
    private let base: any DropDelegate

    init(_ base: any DropDelegate) { self.base = base }

    func validateDrop(info: DropInfo) -> Bool { base.validateDrop(info: info) }
    func dropEntered(info: DropInfo) { base.dropEntered(info: info) }
    func dropUpdated(info: DropInfo) -> DropProposal? { base.dropUpdated(info: info) }
    func dropExited(info: DropInfo) { base.dropExited(info: info) }
    func performDrop(info: DropInfo) -> Bool { base.performDrop(info: info) }
}

private struct RightBarZoneDropDelegate: DropDelegate {
    let targetEntryID: StatusEntryID?
    let controller: NotchIslandController
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        controller.isGridDragging && info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        isTargeted = true
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil
            : .spring(response: 0.25, dampingFraction: 0.78)
        withAnimation(motion) {
            controller.moveTrayDragToRightBar(at: targetEntryID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard validateDrop(info: info) else { return false }
        controller.finishTrayDrag()
        return true
    }
}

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
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil
            : .spring(response: 0.25, dampingFraction: 0.78)
        withAnimation(motion) {
            controller.moveTrayDragToIsland(at: destination)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard validateDrop(info: info) else { return false }
        controller.finishTrayDrag()
        return true
    }
}

private struct IslandGridContainerDropDelegate: DropDelegate {
    let controller: NotchIslandController
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        controller.isGridDragging && info.hasItemsConforming(to: [.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        isTargeted = true
        let motion: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil
            : .spring(response: 0.25, dampingFraction: 0.78)
        withAnimation(motion) {
            controller.moveTrayDragToIsland(at: nil)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard validateDrop(info: info) else { return false }
        controller.finishTrayDrag()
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
            controller.handleEntryClick(
                entry,
                rightClick: false,
                anchorView: anchor.view,
                anchorRect: anchor.view?.bounds ?? .zero
            )
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .overlay { StatusEntryMenuBridge(entry: entry, controller: controller, anchor: anchor) }
        .help(helpText)
    }

    private var helpText: String {
        if controller.isTrayManageMode {
            var tags: [String] = [entry.appName]
            if controller.state.hiddenIDs.contains(entry.id) { tags.append("已隐藏") }
            if controller.state.isBadgeMuted(entry.id) { tags.append("已静音红点") }
            tags.append("点击选中")
            return tags.joined(separator: " · ")
        }
        return "\(entry.tooltipText)（左/右键同原状态栏 · ⌥右键快捷管理）"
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
    private var isTrackingNativeRightClick = false

    init(entry: StatusEntry, controller: NotchIslandController) {
        self.entry = entry
        self.controller = controller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("StatusEntryMenuTarget is created in code") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isRightOrControl = event.type == .rightMouseDown
            || event.type == .rightMouseUp
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return isRightOrControl ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        guard let controller else { return }
        if controller.isTrayManageMode {
            isTrackingNativeRightClick = false
            controller.toggleManageSelection(entry.id)
            return
        }
        // Option + Right-click opens Notch Island's quick single-item management menu immediately.
        if event.modifierFlags.contains(.option), let menu = makeManageMenu(controller: controller) {
            isTrackingNativeRightClick = false
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        // Defer forwarding native right-click until rightMouseUp so the user's physical release
        // never dismisses a freshly opened native status bar menu or popover.
        isTrackingNativeRightClick = true
    }

    override func rightMouseUp(with event: NSEvent) {
        guard isTrackingNativeRightClick else { return }
        isTrackingNativeRightClick = false
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.insetBy(dx: -4, dy: -4).contains(local) else { return }
        controller?.handleEntryClick(
            entry,
            rightClick: true,
            anchorView: self,
            anchorRect: bounds
        )
    }

    override func mouseDown(with event: NSEvent) {
        guard let controller else {
            super.mouseDown(with: event)
            return
        }
        if event.modifierFlags.contains(.control) {
            if controller.isTrayManageMode {
                controller.toggleManageSelection(entry.id)
            } else if event.modifierFlags.contains(.option), let menu = makeManageMenu(controller: controller) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            } else {
                controller.handleEntryClick(
                    entry,
                    rightClick: true,
                    anchorView: self,
                    anchorRect: bounds
                )
            }
        } else {
            super.mouseDown(with: event)
        }
    }

    private func makeManageMenu(controller: NotchIslandController) -> NSMenu? {
        let menu = NSMenu()
        let isMuted = controller.state.isBadgeMuted(entry.id)
        let isHidden = controller.state.hiddenIDs.contains(entry.id)
        menu.addItem(command(isMuted ? "恢复此应用红点通知" : "忽略此应用红点通知", #selector(toggleBadgeMuted)))
        menu.addItem(command(isHidden ? "恢复在抽屉中显示此图标" : "在抽屉中隐藏此图标", #selector(toggleHidden)))
        menu.addItem(.separator())
        menu.addItem(command("退出 \(entry.appName)", #selector(quitApp)))
        return menu
    }

    private func command(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func toggleBadgeMuted() { controller?.toggleBadgeMuted(for: entry) }
    @objc private func toggleHidden() { controller?.toggleEntryHidden(entry) }
    @objc private func quitApp() { controller?.quitOwningApp(for: entry) }
}
