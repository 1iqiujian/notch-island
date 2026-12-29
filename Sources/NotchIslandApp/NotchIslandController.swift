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
    private(set) var entryBadges: [StatusEntryID: NotificationBadge] = [:]
    private(set) var systemStatus: SystemStatusSnapshot
    private(set) var shelfItems: [ShelfItem] = []

    private(set) var rightBarBackdropImage: NSImage?
    private(set) var rightBarFallbackColor: NSColor = NSColor(white: 0.90, alpha: 1)
    private(set) var rightBarBackdropTone: MenuBarBackdropTone = .lightBackdropDarkInk
    private(set) var rightBarClusterWidth: CGFloat = 290

    private(set) var isAccessibilityTrusted = false
    private(set) var isRefreshing = false
    private(set) var isSettingsExpanded = false
    private(set) var isOverlayBypassed = false
    private(set) var isFullscreenHidden = false
    private(set) var isDragHoveringNotch = false
    private(set) var activeHUDEvent: HUDEvent?

    // MARK: - Derived Properties

    var pinnedRightBarEntries: [StatusEntry] {
        state.pinnedRightBarEntries(from: visibleEntries)
    }

    var pinnedLiveStripEntries: [StatusEntry] {
        pinnedRightBarEntries.filter { state.isLiveStrip($0) }
    }

    /// Transparent click-through holes punched in RightStatusBarPanel over pinned visible Layer-25 Live Strips.
    var activeRightBarCutouts: [RightBarCutout] {
        guard !isOverlayBypassed && !isFullscreenHidden else { return [] }
        return RightBarCutout.compute(
            pinnedLiveEntries: pinnedLiveStripEntries,
            geometry: activeDisplay,
            reservedRightWidth: Double(rightBarClusterWidth)
        )
    }

    /// Pinned right-bar items rendered as icons in our HStack (excluding entries already shining through a live cutout).
    var renderedRightBarPinnedEntries: [StatusEntry] {
        let cutoutIDs = Set(activeRightBarCutouts.map(\.entryID))
        return pinnedRightBarEntries.filter { !cutoutIDs.contains($0.id) }
    }

    /// Deduplicated per-application unread list (sorted by unread count descending).
    var unreadApps: [(entry: StatusEntry, badge: NotificationBadge)] {
        var seenApps: Set<String> = []
        var list: [(entry: StatusEntry, badge: NotificationBadge)] = []

        for entry in visibleEntries {
            guard !state.isBadgeMuted(entry.id) else { continue }
            guard let badge = entryBadges[entry.id], badge != .none else { continue }
            let dedupKey = entry.appBundlePath ?? entry.bundleIdentifier ?? entry.id.rawValue
            if seenApps.insert(dedupKey).inserted {
                list.append((entry, badge))
            }
        }
        return list.sorted { lhs, rhs in
            if lhs.badge.numericValue != rhs.badge.numericValue {
                return lhs.badge.numericValue > rhs.badge.numericValue
            }
            return lhs.entry.appName.localizedStandardCompare(rhs.entry.appName) == .orderedAscending
        }
    }

    var unreadSummary: UnreadSummary? {
        let items = unreadApps
        guard !items.isEmpty else { return nil }
        let total = NotificationBadge.aggregate(items.map(\.badge))
        guard total != .none else { return nil }
        return UnreadSummary(
            totalBadge: total,
            leadEntryID: items.first?.entry.id,
            leadAppName: items.first?.entry.appName ?? "",
            unreadAppCount: items.count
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

        return topClearance + headerHeight + bodyHeight + 12
    }

    private func estimatedUnifiedTrayRows() -> Int {
        let maxRowWidth = preferredDrawerWidth - 40
        let spacing = TrayTabView.horizontalSpacing
        var cursorX: CGFloat = 0
        var rows = 1
        for entry in visibleEntries {
            let itemWidth: CGFloat = if let badgeText = entry.badgeText, !badgeText.isEmpty {
                TrayTabView.slotHeight + CGFloat(badgeText.count) * 9 + 14
            } else {
                TrayTabView.slotHeight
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

    @ObservationIgnored private let statusService: any StatusEntryInteracting
    @ObservationIgnored private let persistence: any StatePersisting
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
    @ObservationIgnored private var backdropTask: Task<Void, Never>?
    @ObservationIgnored private var badgeMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var badgeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var liveCutoutMonitorTask: Task<Void, Never>?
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
        badgeService: any NotificationBadgeReading,
        systemStatusService: any SystemStatusMonitoring,
        hudService: any SystemHUDIntercepting,
        fileShelfService: any FileShelfManaging,
        shortcutService: any GlobalShortcutMonitoring,
        backdropService: any MenuBarBackdropSampling
    ) {
        self.statusService = statusService
        self.persistence = persistence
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
        refreshBackdropAsync()
        refreshEntriesAsync(report: false)
        startBadgeMonitor()
        refreshActiveDisplayAndFullscreen(forceSync: true)
        syncHUDInterceptor()
        fileShelfService.setAutoCaptureScreenshots(state.autoCaptureScreenshots)
        if !isAccessibilityTrusted {
            presentPermissionOnboarding()
        }
    }

    func handleScreenParametersChanged() {
        refreshActiveDisplayAndFullscreen(forceSync: true)
        refreshBackdropAsync()
        refreshEntriesAsync(report: false)
    }

    func prepareToTerminate() async {
        isTerminating = true
        workspaceMonitor.stop()
        systemStatusService.stop()
        hudService.stop()
        fileShelfService.stop()
        shortcutService.stop()
        stopOutsideClickMonitor()
        stopOnboardingPermissionPolling()
        hudDismissTask?.cancel()
        fullscreenPeekTask?.cancel()
        liveCutoutMonitorTask?.cancel()
        backdropTask?.cancel()
        discoveryTask?.cancel()
        badgeMonitorTask?.cancel()
        badgeRefreshTask?.cancel()

        let retained = Set(shelfItems.filter(\.isPinned).map(\.id))
        fileShelfService.cleanupEphemeralFiles(except: retained)

        await entryActionTask?.value
        await statusService.waitForTemporaryRevealRestoration()
    }

    // MARK: - Zero-Permission Wallpaper Backdrop & Right-Bar Cutout Tracking

    func refreshBackdropAsync() {
        guard !isTerminating else { return }
        let geometry = activeDisplay
        backdropTask?.cancel()
        backdropTask = Task(priority: .utility) { [weak self, backdropService] in
            let snapshot = await backdropService.sampleRightBarBackdrop(for: geometry)
            guard !Task.isCancelled, let self else { return }
            self.rightBarBackdropImage = snapshot.image
            self.rightBarFallbackColor = snapshot.fallbackColor
            self.rightBarBackdropTone = snapshot.tone
            self.syncWindows()
        }
    }

    func updateRightBarClusterWidth(_ width: CGFloat) {
        guard abs(width - rightBarClusterWidth) > 2 else { return }
        rightBarClusterWidth = width
        syncWindows()
    }

    private func updateLiveCutoutGeometryMonitor() {
        let livePins = pinnedLiveStripEntries
        guard isAccessibilityTrusted, !livePins.isEmpty, !isOverlayBypassed, !isFullscreenHidden, !isTerminating else {
            liveCutoutMonitorTask?.cancel()
            liveCutoutMonitorTask = nil
            return
        }
        guard liveCutoutMonitorTask == nil else { return }
        liveCutoutMonitorTask = Task(priority: .utility) { [weak self, statusService] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, !self.isTerminating {
                do {
                    try await clock.sleep(for: .seconds(3))
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.isTerminating else { return }
                let targets = self.pinnedLiveStripEntries
                guard !targets.isEmpty else {
                    self.liveCutoutMonitorTask = nil
                    return
                }
                let updated = await statusService.refreshLiveEntryGeometry(targets)
                guard !Task.isCancelled, !updated.isEmpty else { continue }
                self.applyUpdatedEntryGeometry(updated)
            }
        }
    }

    private func applyUpdatedEntryGeometry(_ updated: [StatusEntry]) {
        let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var didChange = false
        for i in discoveredEntries.indices {
            if let replacement = byID[discoveredEntries[i].id], discoveredEntries[i] != replacement {
                discoveredEntries[i] = replacement
                didChange = true
            }
        }
        if didChange {
            visibleEntries = state.reconcile(discovered: discoveredEntries)
            syncWindows()
        }
    }

    // MARK: - Window & Event-Driven Display Coordination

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
            backdropImage: rightBarBackdropImage,
            fallbackColor: rightBarFallbackColor,
            solidBlackMode: state.showsLeftBezelBackdrop,
            cutouts: activeRightBarCutouts,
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
            updateLiveCutoutGeometryMonitor()
        }

        updateFullscreenPeekWatcher(active: menuHidden)

        if needsSync {
            syncWindows()
        }
    }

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

    // MARK: - Click-to-Expand, Drag-to-Shelf & Smart Direct Bubble Click

    func expand(to tab: DrawerTab? = nil) {
        let targetTab = tab ?? islandState.activeTab ?? .tray
        let wasExpanded = islandState.isExpanded
        islandState = .expanded(targetTab)
        if !wasExpanded {
            ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(220)
            refreshEntriesAsync(report: false)
            updateOutsideClickMonitor()
        }
        syncWindows()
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
        mirroredMenu?.cancelTracking()
        statusService.restoreTemporaryReveal()
        finishGridDrag()
        islandState = .collapsed
        syncWindows()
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

    /// Smart Direct bubble interaction:
    /// - Volume HUD bubble: toggles mute immediately
    /// - Single unread app: opens/reopens its main `.app` bundle (properly waking Helper-hosted apps like Feishu)
    /// - Multiple unread apps (or right-click): pops a compact native unread menu directly beneath the bubble
    func handleBuddingBubbleClicked(anchorView: NSView?, rightClick: Bool) {
        guard let bubble = activeBuddingBubble else {
            expand(to: .tray)
            return
        }
        switch bubble {
        case .hud(let event):
            if event.kind == .volume, let mutedEvent = hudService.toggleVolumeMute() {
                presentHUDEvent(mutedEvent)
            } else {
                expand(to: .tray)
            }
        case .unread:
            let items = unreadApps
            guard !items.isEmpty else {
                expand(to: .tray)
                return
            }
            if !rightClick && items.count == 1 {
                openOwningApplication(for: items[0].entry)
            } else if let anchorView, anchorView.window != nil {
                showUnreadBubbleMenu(items, anchoredTo: anchorView)
            } else {
                openOwningApplication(for: items[0].entry)
            }
        }
    }

    func openOwningApplication(for entry: StatusEntry) {
        // Resolve nested helper bundles (e.g. Lark Helper.app -> Lark.app) and use NSWorkspace.openApplication
        // so closed or minimized main windows reopen cleanly just like clicking the Dock icon.
        if let appPath = entry.appBundlePath, FileManager.default.fileExists(atPath: appPath) {
            let appURL = URL(fileURLWithPath: appPath)
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return
        }
        if let bundleID = entry.bundleIdentifier,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return
        }
        NSRunningApplication(processIdentifier: entry.pid)?.activate()
    }

    private func showUnreadBubbleMenu(_ items: [(entry: StatusEntry, badge: NotificationBadge)], anchoredTo anchor: NSView) {
        let target = UnreadBubbleMenuTarget(controller: self)
        let menu = target.makeMenu(for: items)
        let y = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        mirroredMenu = menu
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchor)
        }
        mirroredMenu = nil
    }

    // MARK: - HUD Events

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
        syncWindows()
        updateLiveCutoutGeometryMonitor()
    }

    // MARK: - Settings & Accessibility-Only Permission Onboarding

    func toggleDrawerPinned() {
        reconcile { $0.isDrawerPinned.toggle() }
        updateOutsideClickMonitor()
    }

    func toggleSettingsView() {
        isSettingsExpanded.toggle()
        syncWindows()
    }

    func openSettingsPanel() {
        isSettingsExpanded = true
        expand(to: .tray)
    }

    func toggleLeftBezelBackdrop() {
        reconcile { $0.showsLeftBezelBackdrop.toggle() }
    }

    func toggleAutoCaptureScreenshots() {
        reconcile { $0.autoCaptureScreenshots.toggle() }
        fileShelfService.setAutoCaptureScreenshots(state.autoCaptureScreenshots)
    }

    func toggleHUDInterception() {
        reconcile { $0.isHUDInterceptionEnabled.toggle() }
        syncHUDInterceptor()
    }

    func toggleLaunchAtLogin() {
        let target = !loginItemService.isEnabled
        _ = loginItemService.setEnabled(target)
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func quitApp() {
        NSApp.terminate(nil)
    }

    func presentPermissionOnboarding() {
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
                if nextAX != self.isAccessibilityTrusted {
                    self.isAccessibilityTrusted = nextAX
                    if nextAX {
                        self.syncHUDInterceptor()
                        self.refreshEntriesAsync(report: false)
                        self.permissionWindow?.dismissWindow()
                        return
                    }
                }
            }
            self?.permissionPollTask = nil
        }
    }

    func stopOnboardingPermissionPolling() {
        permissionPollTask?.cancel()
        permissionPollTask = nil
    }

    // MARK: - FloatBar Tray Engine

    func refreshEntriesAsync(report: Bool = true) {
        let wasTrusted = isAccessibilityTrusted
        isAccessibilityTrusted = statusService.isAccessibilityTrusted(promptIfNeeded: false)
        if isAccessibilityTrusted && !wasTrusted {
            syncHUDInterceptor()
        }

        let previous = discoveryTask
        previous?.cancel()
        guard isAccessibilityTrusted else {
            isRefreshing = false
            discoveredEntries = []
            reconcile()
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
        reconcile {
            $0.setLiveStrip(next, for: entry)
            // Enabling native passthrough live strip also pins it to the right bar so it shines through immediately.
            if next && !$0.isPinnedToRightBar(entry.id) {
                $0.togglePinnedToRightBar(entry.id)
            }
        }
    }

    func togglePinnedToRightBar(for entry: StatusEntry) {
        reconcile { $0.togglePinnedToRightBar(entry.id) }
    }

    func toggleBadgeMuted(for entry: StatusEntry) {
        let next = !state.isBadgeMuted(entry.id)
        reconcile { $0.setBadgeMuted(next, for: entry.id) }
    }

    func hideEntry(_ entry: StatusEntry) {
        reconcile { $0.hide(entry.id) }
    }

    func unhideAllEntries() {
        reconcile { $0.unhideAll() }
    }

    func quitOwningApp(for entry: StatusEntry) {
        _ = statusService.quitOwningApp(for: entry)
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
        updateLiveCutoutGeometryMonitor()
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
            _ = await action()
        }
    }

    private func showMirroredMenu(_ nodes: [MirroredMenuNode], for entry: StatusEntry, in anchor: NSView, anchorRect: NSRect) {
        let target = MirroredMenuTarget()
        let menu = target.makeMenu(from: nodes)
        let rect = anchorRect.isEmpty ? anchor.bounds : anchorRect
        let y = anchor.isFlipped ? rect.maxY + 4 : rect.minY - 4
        mirroredMenu = menu
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: y), in: anchor)
        }
        mirroredMenu = nil
        guard let path = target.selectedPath, !Task.isCancelled else { return }
        Task { [statusService] in
            _ = await statusService.pressMirroredMenuItem(for: entry, path: path)
        }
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
            }
        }
        expand(to: .shelf)
    }

    func addDroppedImage(_ image: NSImage) {
        let stamp = Int(Date().timeIntervalSince1970)
        guard let url = fileShelfService.cacheEphemeralImage(image, suggestedName: "剪贴图片-\(stamp).png") else { return }
        shelfItems.insert(
            ShelfItem(fileURL: url, origin: .ephemeralImage, isPinned: false, isEphemeralCache: true),
            at: 0
        )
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
        syncWindows()
    }

    func copyShelfItemPath(_ item: ShelfItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.fileURL.path, forType: .string)
    }

    func revealShelfItemInFinder(_ item: ShelfItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
    }

    func shareShelfItemsViaAirDrop(_ items: [ShelfItem], from view: NSView) {
        let urls = items.map(\.fileURL).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        _ = fileShelfService.shareViaAirDrop(urls, from: view)
    }

    func setShelfDragOutActive(_ active: Bool) {
        isShelfDragOutActive = active
    }
}

// MARK: - Unread Bubble Compact Menu Delegate

private final class UnreadBubbleMenuTarget: NSObject {
    private weak var controller: NotchIslandController?
    private var entriesByTag: [Int: StatusEntry] = [:]

    init(controller: NotchIslandController) {
        self.controller = controller
    }

    func makeMenu(for items: [(entry: StatusEntry, badge: NotificationBadge)]) -> NSMenu {
        let menu = NSMenu()
        for (index, pair) in items.enumerated() {
            entriesByTag[index] = pair.entry
            let countLabel = pair.badge.displayText.map { $0.isEmpty ? "新消息" : "\($0) 条未读" } ?? "新消息"
            let item = NSMenuItem(title: "\(pair.entry.appName)  ·  \(countLabel)", action: #selector(openEntry(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            if let icon = controller?.icon(for: pair.entry).copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let muteSubmenu = NSMenu()
        for (index, pair) in items.enumerated() {
            let muteItem = NSMenuItem(title: "忽略 \(pair.entry.appName) 红点", action: #selector(muteEntry(_:)), keyEquivalent: "")
            muteItem.target = self
            muteItem.tag = index
            muteSubmenu.addItem(muteItem)
        }
        let muteParent = NSMenuItem(title: "忽略红点通知", action: nil, keyEquivalent: "")
        muteParent.submenu = muteSubmenu
        menu.addItem(muteParent)

        let expandItem = NSMenuItem(title: "展开灵动岛", action: #selector(expandIsland), keyEquivalent: "")
        expandItem.target = self
        menu.addItem(expandItem)
        return menu
    }

    @objc private func openEntry(_ sender: NSMenuItem) {
        guard let entry = entriesByTag[sender.tag] else { return }
        controller?.openOwningApplication(for: entry)
    }

    @objc private func muteEntry(_ sender: NSMenuItem) {
        guard let entry = entriesByTag[sender.tag] else { return }
        controller?.toggleBadgeMuted(for: entry)
    }

    @objc private func expandIsland() {
        controller?.expand(to: .tray)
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
