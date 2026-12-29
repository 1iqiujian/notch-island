import AppKit
import NotchIslandDomain
import Observation

@Observable
final class NotchIslandController {
    // MARK: - Observable UI State

    private(set) var islandState: IslandState = .collapsed
    private(set) var state: NotchIslandState
    private(set) var activeDisplay: ActiveDisplayGeometry
    private(set) var visibleEntries: [StatusEntry] = []
    private(set) var liveStripImages: [StatusEntryID: NSImage] = [:]
    private(set) var entryBadges: [StatusEntryID: NotificationBadge] = [:]
    private(set) var systemStatus: SystemStatusSnapshot
    private(set) var shelfItems: [ShelfItem] = []

    private(set) var rightBarBackdropImage: NSImage?
    private(set) var rightBarFallbackColor: NSColor = NSColor(white: 0.90, alpha: 1)
    private(set) var rightBarBackdropTone: MenuBarBackdropTone = .lightBackdropDarkInk

    private(set) var isAccessibilityTrusted = false
    private(set) var hasScreenCapturePermission = false
    private(set) var isRefreshing = false
    private(set) var isSettingsExpanded = false
    private(set) var isOverlayBypassed = false
    private(set) var isFullscreenHidden = false
    private(set) var isDragHoveringNotch = false
    private(set) var activeHUDEvent: HUDEvent?
    private(set) var statusMessage: String?

    // MARK: - Derived Properties

    var pinnedRightBarEntries: [StatusEntry] {
        state.pinnedRightBarEntries(from: visibleEntries)
    }

    var drawerLiveStripEntries: [StatusEntry] {
        visibleEntries.filter { state.isLiveStrip($0) }
    }

    var drawerGridEntries: [StatusEntry] {
        visibleEntries.filter { !state.isLiveStrip($0) }
    }

    var showsPermissionOrSettingsView: Bool {
        !isAccessibilityTrusted || isSettingsExpanded
    }

    var showsScreenCaptureBanner: Bool {
        let needsCapture = !drawerLiveStripEntries.isEmpty
            || pinnedRightBarEntries.contains(where: { state.isLiveStrip($0) })
        return isAccessibilityTrusted && !isSettingsExpanded && !hasScreenCapturePermission && needsCapture
    }

    var unreadSummary: UnreadSummary? {
        var seenApps: Set<String> = []
        var badges: [NotificationBadge] = []
        var leadEntry: StatusEntry?
        var leadCount = -1

        for entry in visibleEntries {
            guard !state.isBadgeMuted(entry.id) else { continue }
            guard let badge = entryBadges[entry.id], badge != .none else { continue }
            let dedupKey = entry.appBundlePath ?? entry.bundleIdentifier ?? entry.id.rawValue
            if seenApps.insert(dedupKey).inserted {
                badges.append(badge)
                if badge.numericValue > leadCount {
                    leadCount = badge.numericValue
                    leadEntry = entry
                }
            }
        }
        let total = NotificationBadge.aggregate(badges)
        guard total != .none else { return nil }
        return UnreadSummary(
            totalBadge: total,
            leadEntryID: leadEntry?.id,
            leadAppName: leadEntry?.appName ?? "",
            unreadAppCount: badges.count
        )
    }

    /// Active liquid bubble budding off the right edge of the physical notch (HUD takes priority over unread count).
    var activeBuddingBubble: BuddingBubble? {
        guard !islandState.isExpanded else { return nil }
        if let hud = activeHUDEvent {
            return .hud(hud)
        }
        if let unread = unreadSummary {
            return .unread(unread)
        }
        return nil
    }

    var isLaunchAtLoginEnabled: Bool {
        loginItemService.isEnabled
    }

    var isHUDInterceptorRunning: Bool {
        hudService.isRunning
    }

    var isGridDragging: Bool {
        draggedEntryID != nil
    }

    var preferredDrawerWidth: CGFloat {
        NotchWindowLayout.expandedWidth
    }

    var preferredDrawerHeight: CGFloat {
        let topClearance = CGFloat(activeDisplay.barHeight) + 4
        let headerHeight: CGFloat = 30
        let footerHeight: CGFloat = (statusMessage?.isEmpty == false) ? 18 : 0

        let bodyHeight: CGFloat
        switch islandState.activeTab ?? .tray {
        case .tray:
            if isSettingsExpanded {
                bodyHeight = 114
            } else if !isAccessibilityTrusted {
                bodyHeight = 52
            } else if visibleEntries.isEmpty {
                bodyHeight = 48
            } else {
                let rows = estimatedUnifiedTrayRows()
                let visibleRows = min(4, max(1, rows))
                bodyHeight = CGFloat(visibleRows) * TrayTabView.slotHeight
                    + CGFloat(visibleRows - 1) * TrayTabView.verticalSpacing
                    + 10
            }
        case .shelf:
            if shelfItems.isEmpty {
                bodyHeight = 128
            } else {
                let rows = min(2, (shelfItems.count + 3) / 4)
                bodyHeight = 36 + CGFloat(rows) * 88 + CGFloat(max(0, rows - 1)) * 8 + 10
            }
        case .tasks:
            bodyHeight = 126
        }

        return topClearance + headerHeight + bodyHeight + footerHeight + 12
    }

    private func estimatedUnifiedTrayRows() -> Int {
        let maxRowWidth = preferredDrawerWidth - 40
        let spacing = TrayTabView.horizontalSpacing
        var cursorX: CGFloat = 0
        var rows = 1
        for entry in visibleEntries {
            let itemWidth: CGFloat
            if state.isLiveStrip(entry), let liveImage = liveStripImages[entry.id] {
                let renderHeight: CGFloat = 26
                let aspect = liveImage.size.height > 0 ? (liveImage.size.width / liveImage.size.height) : 4
                itemWidth = min(max(36, (renderHeight * aspect).rounded()), 240) + 16
            } else {
                itemWidth = TrayTabView.slotHeight
            }
            if cursorX > 0 && cursorX + itemWidth > maxRowWidth {
                rows += 1
                cursorX = itemWidth + spacing
            } else {
                cursorX += itemWidth + spacing
            }
        }
        return rows
    }

    // MARK: - Dependencies & Private Tasks

    private struct CaptureTarget: Equatable {
        let id: StatusEntryID
        let pid: Int32
        let frame: EntryRect
    }

    private struct CaptureRequest: Equatable {
        let targets: [CaptureTarget]
        let scaleFactor: CGFloat
        let isDarkSurface: Bool
        let fastCadence: Bool
    }

    @ObservationIgnored private let statusService: any StatusEntryInteracting
    @ObservationIgnored private let persistence: any StatePersisting
    @ObservationIgnored private let captureService: any LiveStripCapturing
    @ObservationIgnored private let badgeService: any NotificationBadgeReading
    @ObservationIgnored private let systemStatusService: any SystemStatusMonitoring
    @ObservationIgnored private let hudService: any SystemHUDIntercepting
    @ObservationIgnored private let fileShelfService: any FileShelfManaging
    @ObservationIgnored private let shortcutService: any GlobalShortcutMonitoring
    @ObservationIgnored private let backdropService: any MenuBarBackdropSampling
    @ObservationIgnored private let loginItemService = LoginItemService()

    @ObservationIgnored private weak var islandPanel: NotchIslandPanel?
    @ObservationIgnored private weak var rightBarPanel: RightStatusBarPanel?
    @ObservationIgnored private weak var leftBackdropPanel: LeftBackdropPanel?
    @ObservationIgnored private weak var permissionWindow: PermissionOnboardingWindow?

    @ObservationIgnored private var discoveredEntries: [StatusEntry] = []
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var backdropTask: Task<Void, Never>?
    @ObservationIgnored private var captureRequest: CaptureRequest?
    @ObservationIgnored private var retriedStreamIDs: Set<StatusEntryID> = []
    @ObservationIgnored private var badgeMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var badgeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var fullscreenPeekTask: Task<Void, Never>?
    @ObservationIgnored private var hudDismissTask: Task<Void, Never>?
    @ObservationIgnored private var permissionPollTask: Task<Void, Never>?
    @ObservationIgnored private var entryActionTask: Task<Void, Never>?
    @ObservationIgnored private var outsideClickMonitor: Any?
    @ObservationIgnored private var lastTriggeredEntryPID: pid_t?
    @ObservationIgnored private var ignoreOutsideClickUntil: ContinuousClock.Instant?
    @ObservationIgnored private var mirroredMenu: NSMenu?
    @ObservationIgnored private var draggedEntryID: StatusEntryID?
    @ObservationIgnored private var needsReorderSave = false
    @ObservationIgnored private var isShelfDragOutActive = false
    @ObservationIgnored private var isTerminating = false

    @ObservationIgnored private lazy var workspaceMonitor = WorkspaceEventMonitor(
        onChange: { [weak self] in self?.refreshEntriesAsync(report: false) },
        onActivate: { [weak self] in
            self?.refreshActiveDisplayAndFullscreen()
            self?.refreshBadgesAsync()
        },
        onSpaceOrAppearanceChange: { [weak self] in
            self?.refreshActiveDisplayAndFullscreen()
            self?.refreshBackdropAsync()
        }
    )

    // MARK: - Init & Lifecycle

    init(
        statusService: any StatusEntryInteracting,
        persistence: any StatePersisting,
        captureService: any LiveStripCapturing,
        badgeService: any NotificationBadgeReading,
        systemStatusService: any SystemStatusMonitoring,
        hudService: any SystemHUDIntercepting,
        fileShelfService: any FileShelfManaging,
        shortcutService: any GlobalShortcutMonitoring,
        backdropService: any MenuBarBackdropSampling
    ) {
        self.statusService = statusService
        self.persistence = persistence
        self.captureService = captureService
        self.badgeService = badgeService
        self.systemStatusService = systemStatusService
        self.hudService = hudService
        self.fileShelfService = fileShelfService
        self.shortcutService = shortcutService
        self.backdropService = backdropService

        let loadedState = persistence.load()
        self.state = loadedState
        self.systemStatus = systemStatusService.currentSnapshot()

        let isDarkSystem = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        self.rightBarFallbackColor = isDarkSystem ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.90, alpha: 1)
        self.rightBarBackdropTone = isDarkSystem ? .darkBackdropLightInk : .lightBackdropDarkInk

        if let screen = NotchWindowLayout.activeScreen() {
            self.activeDisplay = NotchWindowLayout.geometry(for: screen)
        } else {
            self.activeDisplay = ActiveDisplayGeometry.compute(
                displayID: 0,
                screenFrame: EntryRect(x: 0, y: 0, width: 1512, height: 982),
                visibleFrame: EntryRect(x: 0, y: 64, width: 1512, height: 885),
                safeAreaTop: 32,
                auxiliaryTopLeft: EntryRect(x: 0, y: 950, width: 663, height: 32),
                auxiliaryTopRight: EntryRect(x: 848, y: 950, width: 664, height: 32)
            )
        }

        self.shelfItems = loadedState.pinnedShelfPaths.compactMap { path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return ShelfItem(fileURL: URL(fileURLWithPath: path), origin: .droppedFile, isPinned: true)
        }

        captureService.onStreamStopped = { [weak self] id in self?.handleCaptureStreamStopped(id) }
        systemStatusService.onUpdate = { [weak self] snapshot in self?.systemStatus = snapshot }
        hudService.onHUDEvent = { [weak self] event in self?.presentHUDEvent(event) }
        fileShelfService.onAutoCapturedFile = { [weak self] url in self?.handleAutoCapturedScreenshot(url) }
        shortcutService.onToggleOverlayBypass = { [weak self] in self?.toggleOverlayBypass() }
    }

    func connect(
        islandPanel: NotchIslandPanel,
        rightBarPanel: RightStatusBarPanel,
        leftBackdropPanel: LeftBackdropPanel,
        permissionWindow: PermissionOnboardingWindow
    ) {
        self.islandPanel = islandPanel
        self.rightBarPanel = rightBarPanel
        self.leftBackdropPanel = leftBackdropPanel
        self.permissionWindow = permissionWindow
        syncWindows()
    }

    func start() {
        workspaceMonitor.start()
        systemStatusService.start()
        shortcutService.start()
        fileShelfService.setAutoCaptureScreenshots(state.autoCaptureScreenshots)
        checkScreenCapturePermission()
        refreshBackdropAsync()
        refreshEntriesAsync(report: false)
        startBadgeMonitor()
        refreshActiveDisplayAndFullscreen(forceSync: true)
        syncHUDInterceptor()
        if !isAccessibilityTrusted || !hasScreenCapturePermission {
            presentPermissionOnboarding()
        }
    }

    func handleScreenParametersChanged() {
        refreshActiveDisplayAndFullscreen(forceSync: true)
        refreshBackdropAsync()
        refreshEntriesAsync(report: false)
        updateLiveCapture()
    }

    func prepareToTerminate() async {
        isTerminating = true
        workspaceMonitor.stop()
        systemStatusService.stop()
        hudService.stop()
        fileShelfService.stop()
        shortcutService.stop()
        stopOutsideClickMonitor()
        stopPermissionPolling()
        hudDismissTask?.cancel()
        fullscreenPeekTask?.cancel()
        backdropTask?.cancel()
        discoveryTask?.cancel()
        badgeMonitorTask?.cancel()
        badgeRefreshTask?.cancel()
        captureTask?.cancel()
        captureRequest = nil
        liveStripImages.removeAll()

        let retained = Set(shelfItems.filter(\.isPinned).map(\.id))
        fileShelfService.cleanupEphemeralFiles(except: retained)

        await captureService.stopAllStreams()
        await entryActionTask?.value
        await statusService.waitForTemporaryRevealRestoration()
    }

    // MARK: - Wallpaper-Matched Backdrop Sampling

    func refreshBackdropAsync() {
        guard !isTerminating else { return }
        let geometry = activeDisplay
        backdropTask?.cancel()
        backdropTask = Task(priority: .utility) { [weak self, backdropService] in
            let snapshot = await backdropService.sampleRightBarBackdrop(for: geometry)
            guard !Task.isCancelled, let self else { return }
            let toneChanged = self.rightBarBackdropTone != snapshot.tone
            self.rightBarBackdropImage = snapshot.image
            self.rightBarFallbackColor = snapshot.fallbackColor
            self.rightBarBackdropTone = snapshot.tone
            if toneChanged {
                self.updateLiveCapture()
            }
        }
    }

    // MARK: - Window & Event-Driven Display Coordination (0% Idle CPU)

    func syncWindows() {
        guard !isTerminating else { return }
        let showBar = !isOverlayBypassed && !isFullscreenHidden
        let showIsland = !isFullscreenHidden || islandState.isExpanded || activeHUDEvent != nil

        leftBackdropPanel?.update(
            geometry: activeDisplay,
            visible: showBar && state.showsLeftBezelBackdrop
        )
        rightBarPanel?.update(
            geometry: activeDisplay,
            visible: showBar
        )
        islandPanel?.update(
            geometry: activeDisplay,
            state: islandState,
            bubble: activeBuddingBubble,
            preferredDrawerWidth: preferredDrawerWidth,
            preferredDrawerHeight: preferredDrawerHeight,
            dragHovering: isDragHoveringNotch,
            visible: showIsland
        )
    }

    private func refreshActiveDisplayAndFullscreen(forceSync: Bool = false) {
        var needsSync = forceSync
        if let screen = NotchWindowLayout.activeScreen() {
            let nextGeometry = NotchWindowLayout.geometry(for: screen)
            if nextGeometry != activeDisplay {
                activeDisplay = nextGeometry
                needsSync = true
                refreshBackdropAsync()
            }
        }

        let menuHidden = NotchWindowLayout.isMenuBarHiddenForFullscreen(on: activeDisplay.displayID)
        let mouseAtTopEdge = NSEvent.mouseLocation.y >= CGFloat(activeDisplay.screenFrame.y + activeDisplay.screenFrame.height) - 6
        let nextFullscreenHidden = menuHidden && !mouseAtTopEdge && !islandState.isExpanded && !isDragHoveringNotch
        if nextFullscreenHidden != isFullscreenHidden {
            isFullscreenHidden = nextFullscreenHidden
            needsSync = true
            updateLiveCapture()
        }

        updateFullscreenPeekWatcher(active: menuHidden)

        if needsSync {
            syncWindows()
        }
    }

    /// Runs a gentle check ONLY while inside a true fullscreen Space so cursor top-edge peeks reveal the island.
    /// Zero polling on normal desktop Spaces.
    private func updateFullscreenPeekWatcher(active: Bool) {
        guard active, !isTerminating else {
            fullscreenPeekTask?.cancel()
            fullscreenPeekTask = nil
            return
        }
        guard fullscreenPeekTask == nil else { return }
        fullscreenPeekTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, !self.isTerminating {
                do {
                    try await clock.sleep(for: .milliseconds(700))
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.isTerminating else { return }
                self.refreshActiveDisplayAndFullscreen()
            }
        }
    }

    // MARK: - Click-to-Expand & Drag-to-Shelf State Machine

    func expand(to tab: DrawerTab? = nil) {
        let targetTab = tab ?? islandState.activeTab ?? .tray
        let wasExpanded = islandState.isExpanded
        islandState = .expanded(targetTab)
        if !wasExpanded {
            ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(220)
            checkScreenCapturePermission()
            refreshEntriesAsync(report: false)
            updatePermissionPolling()
            updateOutsideClickMonitor()
        }
        syncWindows()
        updateLiveCapture()
    }

    func selectTab(_ tab: DrawerTab) {
        isSettingsExpanded = false
        expand(to: tab)
    }

    func collapseNow() {
        guard islandState.isExpanded else { return }
        isSettingsExpanded = false
        isDragHoveringNotch = false
        stopOutsideClickMonitor()
        stopPermissionPolling()
        mirroredMenu?.cancelTracking()
        statusService.restoreTemporaryReveal()
        finishGridDrag()
        islandState = .collapsed
        syncWindows()
        updateLiveCapture()
    }

    func toggleExpanded(defaultTab: DrawerTab = .tray) {
        if islandState.isExpanded {
            collapseNow()
        } else {
            expand(to: defaultTab)
        }
    }

    func handleDragEnteredNotch() {
        isDragHoveringNotch = true
        expand(to: .shelf)
    }

    func handleDragExitedNotch() {
        isDragHoveringNotch = false
        syncWindows()
    }

    func handleBuddingBubbleClicked() {
        guard let bubble = activeBuddingBubble else {
            expand(to: .tray)
            return
        }
        switch bubble {
        case .unread(let summary):
            if let leadID = summary.leadEntryID,
               let entry = visibleEntries.first(where: { $0.id == leadID }),
               let app = NSRunningApplication(processIdentifier: entry.pid)
            {
                app.activate()
                statusMessage = "已切换到 \(entry.appName)"
            } else {
                expand(to: .tray)
            }
        case .hud:
            expand(to: .tray)
        }
    }

    // MARK: - HUD Events (Budding Status Capsule Bubble)

    func presentHUDEvent(_ event: HUDEvent) {
        activeHUDEvent = event
        syncWindows()
        hudDismissTask?.cancel()
        hudDismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(1_650))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.activeHUDEvent = nil
            self.syncWindows()
        }
    }

    private func syncHUDInterceptor() {
        guard isAccessibilityTrusted && state.isHUDInterceptionEnabled else {
            hudService.stop()
            return
        }
        _ = hudService.startIfPossible()
    }

    // MARK: - Outside Click Dismissal

    private func updateOutsideClickMonitor() {
        guard islandState.isExpanded && !state.isDrawerPinned && !isTerminating else {
            stopOutsideClickMonitor()
            return
        }
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleGlobalMouseDown(at: NSEvent.mouseLocation)
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func handleGlobalMouseDown(at appKitPoint: NSPoint) {
        guard islandState.isExpanded,
              !state.isDrawerPinned,
              mirroredMenu == nil,
              entryActionTask == nil,
              !isGridDragging,
              !isShelfDragOutActive
        else { return }
        if let until = ignoreOutsideClickUntil, ContinuousClock.now < until { return }
        if let islandPanel, islandPanel.frame.contains(appKitPoint) { return }
        if let rightBarPanel, rightBarPanel.frame.contains(appKitPoint) { return }
        if isClickOnMenuOrTriggeredPopover(appKitPoint: appKitPoint) { return }
        collapseNow()
    }

    private func isClickOnMenuOrTriggeredPopover(appKitPoint: NSPoint) -> Bool {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let quartzPoint = CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ownPID = ProcessInfo.processInfo.processIdentifier

        for window in windows {
            guard let boundsDict = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = boundsDict["X"], let y = boundsDict["Y"],
                  let w = boundsDict["Width"], let h = boundsDict["Height"],
                  w > 0, h > 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            let rect = CGRect(x: x, y: y, width: w, height: h)
            guard rect.contains(quartzPoint) else { continue }
            let pid = window[kCGWindowOwnerPID as String] as? pid_t ?? -1
            if pid == ownPID { return true }
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            if layer >= 24 { return true }
            if let triggeredPID = lastTriggeredEntryPID, pid == triggeredPID, layer > 0 { return true }
            return false
        }
        return false
    }

    // MARK: - Right Bar System Actions

    func handleSystemWidgetClick(_ widget: SystemWidgetKind, optionPressed: Bool) {
        if optionPressed {
            openSystemSettings(for: widget)
            return
        }
        Task { [weak self, statusService] in
            let ok = await statusService.triggerNativeSystemWidget(widget)
            guard let self else { return }
            if !ok {
                self.openSystemSettings(for: widget)
            }
        }
    }

    private func openSystemSettings(for widget: SystemWidgetKind) {
        let urlString: String? = switch widget {
        case .wifi: "x-apple.systempreferences:com.apple.wifi-settings-extension"
        case .battery: "x-apple.systempreferences:com.apple.Battery-Settings.extension"
        case .inputSource: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
        case .controlCenter: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension"
        case .clock: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension"
        }
        if let urlString, let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    func toggleOverlayBypass() {
        isOverlayBypassed.toggle()
        statusMessage = isOverlayBypassed ? "已临时隐藏右栏覆盖层（按 ⌥⌘B 恢复）" : "已恢复重写状态栏"
        syncWindows()
        updateLiveCapture()
    }

    // MARK: - Settings & Permissions

    func toggleDrawerPinned() {
        let next = !state.isDrawerPinned
        reconcile { $0.isDrawerPinned = next }
        updateOutsideClickMonitor()
        statusMessage = next ? "已钉住抽屉（保持展开）" : "已取消钉住"
    }

    func toggleSettingsView() {
        isSettingsExpanded.toggle()
        if isSettingsExpanded {
            checkScreenCapturePermission()
            updatePermissionPolling()
        }
        syncWindows()
    }

    func openSettingsPanel() {
        isSettingsExpanded = true
        expand(to: .tray)
        checkScreenCapturePermission()
        updatePermissionPolling()
    }

    func toggleLeftBezelBackdrop() {
        reconcile { $0.showsLeftBezelBackdrop.toggle() }
        statusMessage = state.showsLeftBezelBackdrop ? "已切换为纯黑顶部隐藏刘海模式" : "已恢复左栏统一壁纸质感"
        syncWindows()
        updateLiveCapture()
    }

    func toggleAutoCaptureScreenshots() {
        reconcile { $0.autoCaptureScreenshots.toggle() }
        fileShelfService.setAutoCaptureScreenshots(state.autoCaptureScreenshots)
        statusMessage = state.autoCaptureScreenshots ? "已开启最新截图自动入架" : "已关闭截图自动入架"
    }

    func toggleHUDInterception() {
        reconcile { $0.isHUDInterceptionEnabled.toggle() }
        syncHUDInterceptor()
        statusMessage = state.isHUDInterceptionEnabled ? "已开启刘海音量/亮度 HUD 接管" : "已关闭刘海 HUD 接管"
    }

    func toggleLaunchAtLogin() {
        let target = !loginItemService.isEnabled
        switch loginItemService.setEnabled(target) {
        case .enabled: statusMessage = "已开启登录时启动"
        case .disabled: statusMessage = "已关闭登录时启动"
        case .requiresApproval: statusMessage = "请在系统设置「登录项」中允许刘海灵动岛"
        case .failed(let reason): statusMessage = "登录启动设置失败：\(reason)"
        }
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        statusMessage = "请把 NotchIsland.app 拖入「辅助功能」列表并勾选"
        updatePermissionPolling()
    }

    func requestScreenCapturePermission() {
        captureService.requestScreenCapturePermission()
        statusMessage = "勾选屏幕录制后请点击「重启生效」"
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func relaunchApp() {
        let appPath = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.35; /usr/bin/open \"$1\"", "--", appPath]
        try? process.run()
        NSApp.terminate(nil)
    }

    func quitApp() {
        NSApp.terminate(nil)
    }

    private func checkScreenCapturePermission() {
        let hadPermission = hasScreenCapturePermission
        hasScreenCapturePermission = captureService.hasScreenCapturePermission()
        if hasScreenCapturePermission && !hadPermission {
            refreshBackdropAsync()
        }
    }

    func presentPermissionOnboarding() {
        checkScreenCapturePermission()
        isAccessibilityTrusted = statusService.isAccessibilityTrusted(promptIfNeeded: false)
        permissionWindow?.presentCenteredOrDocked()
    }

    func startOnboardingPermissionPolling() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, self.permissionWindow?.isVisible == true {
                do {
                    try await clock.sleep(for: .milliseconds(800))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                let nextAX = self.statusService.isAccessibilityTrusted(promptIfNeeded: false)
                let nextSC = self.captureService.hasScreenCapturePermission()
                let changed = (nextAX != self.isAccessibilityTrusted) || (nextSC != self.hasScreenCapturePermission)
                if changed {
                    self.isAccessibilityTrusted = nextAX
                    self.hasScreenCapturePermission = nextSC
                    if nextAX {
                        self.syncHUDInterceptor()
                        self.refreshEntriesAsync(report: false)
                    }
                    if nextSC {
                        self.refreshBackdropAsync()
                        self.updateLiveCapture(retryMissing: true)
                    }
                }
                if self.isAccessibilityTrusted && self.hasScreenCapturePermission {
                    self.permissionWindow?.dismissWindow()
                    return
                }
            }
            self?.permissionPollTask = nil
        }
    }

    func stopOnboardingPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    private func updatePermissionPolling() {
        if permissionWindow?.isVisible == true {
            startOnboardingPermissionPolling()
        } else {
            stopPermissionPolling()
        }
    }

    private func stopPermissionPolling() {
        stopOnboardingPermissionPolling()
    }

    // MARK: - FloatBar Tray Engine

    func refreshEntriesAsync(report: Bool = true) {
        let wasTrusted = isAccessibilityTrusted
        isAccessibilityTrusted = statusService.isAccessibilityTrusted(promptIfNeeded: false)
        if isAccessibilityTrusted && !wasTrusted {
            statusMessage = nil
            syncHUDInterceptor()
        }
        checkScreenCapturePermission()

        let previous = discoveryTask
        previous?.cancel()
        guard isAccessibilityTrusted else {
            isRefreshing = false
            discoveredEntries = []
            reconcile()
            if report || wasTrusted { statusMessage = "请先授予辅助功能权限" }
            return
        }

        isRefreshing = true
        discoveryTask = Task(priority: .userInitiated) { [weak self, statusService] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let entries = await statusService.discoverEntries()
            guard !Task.isCancelled, let self else { return }
            self.discoveryTask = nil
            self.isRefreshing = false
            self.discoveredEntries = entries
            self.reconcile()
            if report {
                self.updateLiveCapture(retryMissing: true)
                self.statusMessage = "已刷新 \(self.visibleEntries.count) 个状态栏图标"
            }
        }
    }

    func icon(for entry: StatusEntry) -> NSImage {
        statusService.icon(for: entry)
    }

    func notificationBadge(for entry: StatusEntry) -> NotificationBadge {
        guard !state.isBadgeMuted(entry.id) else { return .none }
        return entryBadges[entry.id] ?? .none
    }

    func handleEntryPrimaryClick(_ entry: StatusEntry, anchorView: NSView?, anchorRect: NSRect, optionPressed: Bool) {
        let rightClick = optionPressed && !entry.isOccludedByNotch
        runEntryAction(for: entry, rightClick: rightClick) { [weak self, weak anchorView] in
            guard let self else { return nil }
            if rightClick {
                return await self.statusService.triggerRightClickOnVisibleItem(for: entry)
            }
            if entry.hasNativeMenu {
                let nodes = await self.statusService.readMirroredMenu(for: entry)
                guard !Task.isCancelled else { return nil }
                if !nodes.isEmpty, let anchorView, anchorView.window != nil {
                    self.showMirroredMenu(nodes, for: entry, in: anchorView, anchorRect: anchorRect)
                    return nil
                }
            }
            if entry.isOccludedByNotch {
                return await self.statusService.triggerOccludedPopoverWithTempReveal(for: entry)
            }
            return await self.statusService.triggerPrimaryAction(for: entry)
        }
    }

    func forwardRightClick(for entry: StatusEntry) {
        runEntryAction(for: entry, rightClick: true) { [statusService] in
            await statusService.triggerRightClickOnVisibleItem(for: entry)
        }
    }

    func toggleLiveStrip(for entry: StatusEntry) {
        let next = !state.isLiveStrip(entry)
        reconcile { $0.setLiveStrip(next, for: entry) }
        updateLiveCapture(retryMissing: true)
        statusMessage = next ? "\(entry.appName) 已设为实时监控条" : "\(entry.appName) 已恢复普通图标"
    }

    func togglePinnedToRightBar(for entry: StatusEntry) {
        let willPin = !state.isPinnedToRightBar(entry.id)
        reconcile { $0.togglePinnedToRightBar(entry.id) }
        updateLiveCapture(retryMissing: true)
        statusMessage = willPin ? "已将 \(entry.appName) 钉选到右栏" : "已取消 \(entry.appName) 右栏钉选"
    }

    func toggleBadgeMuted(for entry: StatusEntry) {
        let next = !state.isBadgeMuted(entry.id)
        reconcile { $0.setBadgeMuted(next, for: entry.id) }
        statusMessage = next ? "已忽略 \(entry.appName) 红点通知" : "已恢复 \(entry.appName) 红点通知"
    }

    func hideEntry(_ entry: StatusEntry) {
        reconcile { $0.hide(entry.id) }
        statusMessage = "已隐藏 \(entry.appName)（可在设置中恢复）"
    }

    func unhideAllEntries() {
        reconcile { $0.unhideAll() }
        statusMessage = "已恢复全部隐藏图标"
    }

    func quitOwningApp(for entry: StatusEntry) {
        if statusService.quitOwningApp(for: entry) {
            statusMessage = "正在退出 \(entry.appName)"
        }
    }

    func beginGridDrag(_ id: StatusEntryID) {
        draggedEntryID = id
        needsReorderSave = false
    }

    func moveGridDrag(to destinationID: StatusEntryID) {
        guard let sourceID = draggedEntryID, sourceID != destinationID else { return }
        var next = state
        next.moveEntry(fromID: sourceID, toID: destinationID)
        guard next.orderedIDs != state.orderedIDs else { return }
        state = next
        visibleEntries = state.reconcile(discovered: discoveredEntries)
        needsReorderSave = true
    }

    func persistGridDrag() {
        guard needsReorderSave else { return }
        needsReorderSave = false
        persistence.save(state)
    }

    func finishGridDrag() {
        persistGridDrag()
        draggedEntryID = nil
    }

    private func reconcile(_ mutate: ((inout NotchIslandState) -> Void)? = nil) {
        var next = state
        mutate?(&next)
        let visible = next.reconcile(discovered: discoveredEntries)
        let changed = next != state
        state = next
        visibleEntries = visible
        if changed {
            persistence.save(next)
        }
        syncWindows()
        refreshBadgesAsync()
        updateLiveCapture()
    }

    private func runEntryAction(
        for entry: StatusEntry,
        rightClick: Bool,
        action: @escaping @MainActor () async -> TriggerOutcome?
    ) {
        statusService.restoreTemporaryReveal()
        guard entryActionTask == nil else { return }
        lastTriggeredEntryPID = entry.pid
        ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(350)
        entryActionTask = Task { [weak self, statusService] in
            defer {
                self?.entryActionTask = nil
                self?.ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(250)
            }
            await statusService.waitForTemporaryRevealRestoration()
            guard !Task.isCancelled else { return }
            if let outcome = await action(), !Task.isCancelled {
                self?.report(outcome, entry: entry, rightClick: rightClick)
            }
        }
    }

    private func showMirroredMenu(_ nodes: [MirroredMenuNode], for entry: StatusEntry, in anchor: NSView, anchorRect: NSRect) {
        let target = MirroredMenuTarget()
        let menu = target.makeMenu(from: nodes)
        let rect = anchorRect.isEmpty ? anchor.bounds : anchorRect
        let y = anchor.isFlipped ? rect.maxY + 4 : rect.minY - 4
        mirroredMenu = menu
        report(.mirroredMenuOpened(itemCount: nodes.count(where: { !$0.isSeparator })), entry: entry, rightClick: false)
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: y), in: anchor)
        }
        mirroredMenu = nil
        guard let path = target.selectedPath, !Task.isCancelled else { return }
        Task { [weak self, statusService] in
            let outcome = await statusService.pressMirroredMenuItem(for: entry, path: path)
            self?.report(outcome, entry: entry, rightClick: false)
        }
    }

    private func report(_ outcome: TriggerOutcome, entry: StatusEntry, rightClick: Bool) {
        switch outcome {
        case .mirroredMenuOpened(let count):
            statusMessage = "\(entry.appName) · \(count) 个菜单项"
        case .mirroredMenuItemPressed(let title):
            statusMessage = "已执行 \(entry.appName) · \(title)"
        case .triggered:
            statusMessage = rightClick ? "已转发右键 · \(entry.appName)" : "已触发 \(entry.appName)"
        case .temporarilyRevealedAndTriggered:
            statusMessage = "已临时移出并打开 \(entry.appName)"
        case .activatedOwningApp:
            statusMessage = "已切换到 \(entry.appName)"
        case .accessibilityDenied:
            statusMessage = "需要辅助功能权限"
        case .entryNotFound:
            statusMessage = "未找到 \(entry.appName)，请刷新"
        case .actionFailed(let code):
            statusMessage = "触发 \(entry.appName) 失败 (\(code))"
        }
    }

    // MARK: - Live Strip Capture (Adaptive Dark/Light Contrast)

    func updateLiveCapture(retryMissing: Bool = false) {
        guard !isTerminating else { return }
        if retryMissing { retriedStreamIDs.removeAll() }

        var desired: [StatusEntry] = []
        if islandState == .expanded(.tray) {
            desired.append(contentsOf: drawerLiveStripEntries)
        }
        if !isOverlayBypassed && !isFullscreenHidden {
            for entry in pinnedRightBarEntries where state.isLiveStrip(entry) {
                if !desired.contains(where: { $0.id == entry.id }) {
                    desired.append(entry)
                }
            }
        }

        let visibleDesired = desired.filter { !$0.isOccludedByNotch }
        guard !visibleDesired.isEmpty, hasScreenCapturePermission else {
            if captureRequest != nil {
                captureRequest = nil
                captureTask?.cancel()
                captureTask = Task { [captureService] in
                    await captureService.stopAllStreams()
                }
            }
            return
        }

        let scale = NotchWindowLayout.screen(for: activeDisplay.displayID)?.backingScaleFactor ?? 2
        let isDarkSurface = islandState == .expanded(.tray)
            ? true
            : (state.showsLeftBezelBackdrop || rightBarBackdropTone.isDarkBackdrop)
        let request = CaptureRequest(
            targets: visibleDesired.map { CaptureTarget(id: $0.id, pid: $0.pid, frame: $0.frame) },
            scaleFactor: scale,
            isDarkSurface: isDarkSurface,
            fastCadence: islandState == .expanded(.tray)
        )
        guard request != captureRequest else { return }
        captureRequest = request
        captureTask?.cancel()
        captureTask = Task { [weak self, captureService] in
            await captureService.updateActiveStreams(
                entries: visibleDesired,
                scaleFactor: scale,
                isDarkSurface: isDarkSurface,
                fastCadence: request.fastCadence
            ) { [weak self] id, image in
                guard let self else { return }
                let prevSize = self.liveStripImages[id]?.size
                self.liveStripImages[id] = image
                // Re-sync drawer height once the auto-trimmed live strip width arrives.
                if self.islandState == .expanded(.tray) && prevSize != image.size {
                    self.syncWindows()
                }
            }
        }
    }

    private func handleCaptureStreamStopped(_ id: StatusEntryID) {
        liveStripImages.removeValue(forKey: id)
        guard !retriedStreamIDs.contains(id) else { return }
        retriedStreamIDs.insert(id)
        captureRequest = nil
        refreshEntriesAsync(report: false)
    }

    // MARK: - Low-Overhead Badge Monitor (5s cadence + instant on app activation)

    private func startBadgeMonitor() {
        badgeMonitorTask?.cancel()
        badgeMonitorTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, !self.isTerminating {
                do {
                    try await clock.sleep(for: .seconds(5))
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.isTerminating else { return }
                self.refreshBadgesAsync()
            }
        }
    }

    func refreshBadgesAsync() {
        let entries = visibleEntries
        guard !entries.isEmpty else {
            if !entryBadges.isEmpty {
                entryBadges = [:]
                syncWindows()
            }
            return
        }
        badgeRefreshTask?.cancel()
        badgeRefreshTask = Task(priority: .utility) { [weak self, badgeService] in
            let updated = await badgeService.readBadges(for: entries)
            guard !Task.isCancelled, let self else { return }
            guard updated != self.entryBadges else { return }
            self.entryBadges = updated
            self.syncWindows()
        }
    }

    // MARK: - File Shelf Operations

    func addDroppedFileURLs(_ urls: [URL]) {
        var added = 0
        for url in urls {
            let standardized = url.standardizedFileURL
            guard FileManager.default.fileExists(atPath: standardized.path) else { continue }
            if let existingIndex = shelfItems.firstIndex(where: { $0.id == standardized.path }) {
                let item = shelfItems.remove(at: existingIndex)
                shelfItems.insert(item, at: 0)
            } else {
                let pinned = state.pinnedShelfPaths.contains(standardized.path)
                shelfItems.insert(
                    ShelfItem(fileURL: standardized, origin: .droppedFile, isPinned: pinned),
                    at: 0
                )
                added += 1
            }
        }
        if added > 0 {
            statusMessage = "已暂存 \(added) 个文件引用"
        }
        expand(to: .shelf)
    }

    func addDroppedImage(_ image: NSImage) {
        let stamp = Int(Date().timeIntervalSince1970)
        guard let url = fileShelfService.cacheEphemeralImage(image, suggestedName: "剪贴图片-\(stamp).png") else {
            statusMessage = "图片暂存失败"
            return
        }
        shelfItems.insert(
            ShelfItem(fileURL: url, origin: .ephemeralImage, isPinned: false, isEphemeralCache: true),
            at: 0
        )
        statusMessage = "已暂存图片到暂存架"
        expand(to: .shelf)
    }

    private func handleAutoCapturedScreenshot(_ url: URL) {
        guard state.autoCaptureScreenshots else { return }
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else { return }
        guard !shelfItems.contains(where: { $0.id == standardized.path }) else { return }
        shelfItems.insert(
            ShelfItem(fileURL: standardized, origin: .autoScreenshot, isPinned: false),
            at: 0
        )
        statusMessage = "已自动收录新截图：\(standardized.lastPathComponent)"
        if islandState.isExpanded {
            syncWindows()
        }
    }

    func shelfThumbnail(for item: ShelfItem) -> NSImage {
        fileShelfService.thumbnail(for: item.fileURL, size: CGSize(width: 96, height: 64))
    }

    func togglePinShelfItem(_ item: ShelfItem) {
        guard let index = shelfItems.firstIndex(where: { $0.id == item.id }) else { return }
        let nextPinned = !shelfItems[index].isPinned
        shelfItems[index].isPinned = nextPinned
        reconcile { $0.setShelfPathPinned(nextPinned, path: item.fileURL.path) }
        statusMessage = nextPinned ? "已钉住（重启保留）：\(item.displayName)" : "已取消钉住：\(item.displayName)"
    }

    func removeShelfItem(_ item: ShelfItem) {
        shelfItems.removeAll { $0.id == item.id }
        if item.isPinned {
            reconcile { $0.setShelfPathPinned(false, path: item.fileURL.path) }
        }
        if item.isEphemeralCache {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        syncWindows()
    }

    func clearUnpinnedShelfItems() {
        let removed = shelfItems.filter { !$0.isPinned }
        shelfItems.removeAll { !$0.isPinned }
        for item in removed where item.isEphemeralCache {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        statusMessage = "已清空未钉选暂存项"
        syncWindows()
    }

    func copyShelfItemPath(_ item: ShelfItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.fileURL.path, forType: .string)
        statusMessage = "已复制路径：\(item.displayName)"
    }

    func revealShelfItemInFinder(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }

    func shareShelfItemsViaAirDrop(_ items: [ShelfItem], from view: NSView) {
        let urls = items.map(\.fileURL).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else {
            statusMessage = "没有可隔空投送的有效文件"
            return
        }
        if fileShelfService.shareViaAirDrop(urls, from: view) {
            statusMessage = "已打开隔空投送（\(urls.count) 项）"
        } else {
            statusMessage = "当前环境无法启动隔空投送"
        }
    }

    func setShelfDragOutActive(_ active: Bool) {
        isShelfDragOutActive = active
    }
}

// MARK: - In-Place Mirrored Menu Delegate

private final class MirroredMenuTarget: NSObject {
    private(set) var selectedPath: [Int]?

    func makeMenu(from nodes: [MirroredMenuNode]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        populate(menu, with: nodes)
        return menu
    }

    private func populate(_ menu: NSMenu, with nodes: [MirroredMenuNode]) {
        for node in nodes {
            if node.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: node.title, action: nil, keyEquivalent: "")
            item.isEnabled = node.isEnabled
            if !node.markChar.isEmpty {
                item.state = node.markChar == "-" ? .mixed : .on
            }
            if !node.children.isEmpty {
                let submenu = NSMenu(title: node.title)
                submenu.autoenablesItems = false
                populate(submenu, with: node.children)
                item.submenu = submenu
            } else if node.isEnabled {
                item.target = self
                item.action = #selector(selectItem(_:))
                item.representedObject = node.path
            }
            menu.addItem(item)
        }
    }

    @objc private func selectItem(_ sender: NSMenuItem) {
        selectedPath = sender.representedObject as? [Int]
    }
}
