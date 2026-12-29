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
    private(set) var shelfItems: [ShelfItem] = []

    private(set) var isAccessibilityTrusted = false
    private(set) var isRefreshing = false
    private(set) var isSettingsExpanded = false
    /// When true, the native Menu Bar Separator shrinks to a subtle `|` handle so the user can freely
    /// `⌘+Drag` any icon or Live Strip (Stats, Surge, etc.) to either side of the divider.
    private(set) var isArrangeMode = false
    private(set) var isFullscreenHidden = false
    private(set) var isDragHoveringNotch = false
    private(set) var isMovingTopBarEntry = false
    private(set) var pendingRelaunchHint: (entry: StatusEntry, message: String)?
    private(set) var activeHUDEvent: HUDEvent?
    private(set) var draftRightBarIDs: [StatusEntryID]?
    private(set) var draftIslandIDs: [StatusEntryID]?
    private(set) var activeDraggedEntryID: StatusEntryID?
    private(set) var taskStore = TaskStoreState()
    private(set) var hookInstallStatus: [TaskSource: Bool] = [:]
    private(set) var hookActionFeedback: String?
    private(set) var didCopyTerminalSnippet = false
    private(set) var isHoveringTaskBubble = false
    private(set) var isHoveringTaskBubbleClose = false
    private(set) var taskNow = Date()

    // MARK: - Derived Properties

    /// Third-party status entries currently live on the native macOS right menu bar (left-to-right).
    var liveRightBarEntries: [StatusEntry] {
        visibleEntries
            .filter { isEntryVisibleOnNativeRightBar($0) }
            .sorted { lhs, rhs in
                if abs(lhs.frame.x - rhs.frame.x) > 1 {
                    return lhs.frame.x < rhs.frame.x
                }
                return lhs.appName.localizedStandardCompare(rhs.appName) == .orderedAscending
            }
    }

    /// Third-party status entries currently tucked inside Notch Island (preserving custom drawer order).
    var liveIslandEntries: [StatusEntry] {
        visibleEntries.filter { !isEntryVisibleOnNativeRightBar($0) }
    }

    /// Entries rendered in the top「常驻右栏」strip (reflects in-progress draft edits smoothly before confirmation).
    var displayedRightBarEntries: [StatusEntry] {
        guard let draft = draftRightBarIDs else { return liveRightBarEntries }
        let byID = Dictionary(uniqueKeysWithValues: visibleEntries.map { ($0.id, $0) })
        return draft.compactMap { byID[$0] }
    }

    /// Entries rendered in the lower「灵动岛」grid (reflects in-progress draft edits smoothly before confirmation).
    var displayedIslandEntries: [StatusEntry] {
        guard let draftIsland = draftIslandIDs else { return liveIslandEntries }
        let byID = Dictionary(uniqueKeysWithValues: visibleEntries.map { ($0.id, $0) })
        let inRight = Set(draftRightBarIDs ?? [])
        var seen = Set<StatusEntryID>()
        var result: [StatusEntry] = []
        for id in draftIsland where !inRight.contains(id) {
            if let entry = byID[id], seen.insert(id).inserted {
                result.append(entry)
            }
        }
        // Append any newly discovered tucked entry that arrived mid-edit.
        for entry in visibleEntries where !inRight.contains(entry.id) && seen.insert(entry.id).inserted {
            result.append(entry)
        }
        return result
    }

    /// True whenever the user has staged additions, removals, or reordering in「常驻右栏」awaiting confirmation.
    var hasPendingRightBarEdits: Bool {
        guard let draft = draftRightBarIDs else { return false }
        let liveIDs = liveRightBarEntries.map(\.id)
        let validDraft = draft.filter { id in visibleEntries.contains(where: { $0.id == id }) }
        return validDraft != liveIDs
    }

    /// Deduplicated per-application unread list for **tucked/hidden** apps ONLY.
    /// Apps already visible on the native right bar display their own macOS badge natively, so we never duplicate them.
    var unreadApps: [(entry: StatusEntry, badge: NotificationBadge)] {
        var seenApps: Set<String> = []
        var list: [(entry: StatusEntry, badge: NotificationBadge)] = []

        for entry in visibleEntries {
            guard !isEntryVisibleOnNativeRightBar(entry) else { continue }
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

    /// Active key-node AI/terminal task bubble (`needs_attention > failed > recently completed`; `.running` stays silent).
    var activeTaskBubble: TaskBubbleSummary? {
        taskStore.activeBubbleSummary(at: Date())
    }

    /// Active liquid bubble budding off the right edge of the physical notch
    /// (System HUD > Key-node AI Task > Hidden-app Unread Badge).
    var activeBuddingBubble: BuddingBubble? {
        guard !islandState.isExpanded else { return nil }
        if let hud = activeHUDEvent {
            return .hud(hud)
        }
        if let taskBubble = activeTaskBubble {
            return .task(taskBubble)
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
        activeDraggedEntryID != nil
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
                let topZoneHeight: CGFloat = 44
                let hintHeight: CGFloat = pendingRelaunchHint == nil ? 0 : 32
                let rows = estimatedUnifiedTrayRows(for: displayedIslandEntries)
                let visibleRows = min(4, max(1, rows))
                let gridHeight = CGFloat(visibleRows) * TrayTabView.slotHeight
                    + CGFloat(visibleRows - 1) * TrayTabView.verticalSpacing
                    + 10
                bodyHeight = topZoneHeight + hintHeight + gridHeight
            }
        case .shelf:
            if shelfItems.isEmpty {
                bodyHeight = 128
            } else {
                let rows = min(2, (shelfItems.count + 3) / 4)
                bodyHeight = 36 + CGFloat(rows) * 88 + CGFloat(max(0, rows - 1)) * 8 + 10
            }
        case .tasks:
            let headerStrip: CGFloat = 33
            let feedbackHeight: CGFloat = hookActionFeedback == nil ? 0 : 30
            if taskStore.tasks.isEmpty {
                bodyHeight = headerStrip + feedbackHeight + 92
            } else {
                let visibleRows = min(4, taskStore.tasks.count)
                bodyHeight = headerStrip + feedbackHeight + CGFloat(visibleRows) * 48 + CGFloat(max(0, visibleRows - 1)) * 5 + 8
            }
        }

        return topClearance + headerHeight + bodyHeight + 12
    }

    private func estimatedUnifiedTrayRows(for entries: [StatusEntry]) -> Int {
        guard !entries.isEmpty else { return 1 }
        let maxRowWidth = preferredDrawerWidth - 40
        let spacing = TrayTabView.horizontalSpacing
        var cursorX: CGFloat = 0
        var rows = 1
        for entry in entries {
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
    @ObservationIgnored private let separatorService: any MenuBarSeparating
    @ObservationIgnored private let hudService: any SystemHUDIntercepting
    @ObservationIgnored private let fileShelfService: any FileShelfManaging
    @ObservationIgnored private let shortcutService: any GlobalShortcutMonitoring
    @ObservationIgnored private let taskServer: any TaskEventServing
    @ObservationIgnored private let taskHookService: any TaskHookManaging
    @ObservationIgnored private let loginItemService = LoginItemService()

    @ObservationIgnored private weak var islandPanel: NotchIslandPanel?
    @ObservationIgnored private weak var permissionWindow: PermissionOnboardingWindow?

    @ObservationIgnored private var discoveredEntries: [StatusEntry] = []
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var badgeMonitorTask: Task<Void, Never>?
    @ObservationIgnored private var badgeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var fullscreenPeekTask: Task<Void, Never>?
    @ObservationIgnored private var hudDismissTask: Task<Void, Never>?
    @ObservationIgnored private var taskBubbleExpireTask: Task<Void, Never>?
    @ObservationIgnored private var taskReaperTask: Task<Void, Never>?
    @ObservationIgnored private var taskClockTask: Task<Void, Never>?
    @ObservationIgnored private var copyResetTask: Task<Void, Never>?
    @ObservationIgnored private var permissionPollTask: Task<Void, Never>?
    @ObservationIgnored private var entryActionTask: Task<Void, Never>?
    @ObservationIgnored private var temporarySeparatorRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var relaunchHintDismissTask: Task<Void, Never>?
    @ObservationIgnored private var outsideClickMonitor: Any?
    @ObservationIgnored private var lastTriggeredEntryPID: pid_t?
    @ObservationIgnored private var ignoreOutsideClickUntil: ContinuousClock.Instant?
    @ObservationIgnored private var mirroredMenu: NSMenu?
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
        }
    )

    // MARK: - Init & Lifecycle

    init(
        statusService: any StatusEntryInteracting,
        persistence: any StatePersisting,
        badgeService: any NotificationBadgeReading,
        separatorService: any MenuBarSeparating,
        hudService: any SystemHUDIntercepting,
        fileShelfService: any FileShelfManaging,
        shortcutService: any GlobalShortcutMonitoring,
        taskServer: any TaskEventServing,
        taskHookService: any TaskHookManaging
    ) {
        self.statusService = statusService
        self.persistence = persistence
        self.badgeService = badgeService
        self.separatorService = separatorService
        self.hudService = hudService
        self.fileShelfService = fileShelfService
        self.shortcutService = shortcutService
        self.taskServer = taskServer
        self.taskHookService = taskHookService

        let loadedState = persistence.load()
        self.state = loadedState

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

        separatorService.onToggleArrangeMode = { [weak self] in self?.toggleArrangeMode() }
        separatorService.onRequestContextMenu = { [weak self] in self?.makeQuickContextMenu() }
        hudService.onHUDEvent = { [weak self] event in self?.presentHUDEvent(event) }
        fileShelfService.onAutoCapturedFile = { [weak self] url in self?.handleAutoCapturedScreenshot(url) }
        shortcutService.onToggleOverlayBypass = { [weak self] in self?.toggleArrangeMode() }
        taskServer.onTaskEvent = { [weak self] payload in self?.handleIncomingTaskEvent(payload) }
    }

    func connect(
        islandPanel: NotchIslandPanel,
        permissionWindow: PermissionOnboardingWindow
    ) {
        self.islandPanel = islandPanel
        self.permissionWindow = permissionWindow
        syncWindows()
    }

    func start() {
        workspaceMonitor.start()
        separatorService.start()
        shortcutService.start()
        refreshHookInstallStatus()
        taskServer.start()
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
        refreshEntriesAsync(report: false)
    }

    func prepareToTerminate() async {
        isTerminating = true
        workspaceMonitor.stop()
        separatorService.stop()
        hudService.stop()
        fileShelfService.stop()
        shortcutService.stop()
        taskServer.stop()
        stopOutsideClickMonitor()
        stopOnboardingPermissionPolling()
        hudDismissTask?.cancel()
        taskBubbleExpireTask?.cancel()
        taskReaperTask?.cancel()
        taskClockTask?.cancel()
        copyResetTask?.cancel()
        fullscreenPeekTask?.cancel()
        temporarySeparatorRestoreTask?.cancel()
        relaunchHintDismissTask?.cancel()
        discoveryTask?.cancel()
        badgeMonitorTask?.cancel()
        badgeRefreshTask?.cancel()

        let retained = Set(shelfItems.filter(\.isPinned).map(\.id))
        fileShelfService.cleanupEphemeralFiles(except: retained)

        await entryActionTask?.value
        await statusService.waitForTemporaryRevealRestoration()
    }

    // MARK: - Native Menu Bar Separator & Arrange Mode

    func toggleArrangeMode() {
        temporarySeparatorRestoreTask?.cancel()
        temporarySeparatorRestoreTask = nil
        isArrangeMode.toggle()
        if isArrangeMode {
            // Collapse the expanded drawer immediately so the entire right bar (848..1512)
            // and the native `>` divider handle are 100% unobstructed for manual ⌘+Drag.
            collapseNow()
        }
        separatorService.setHidingLeftItems(!isArrangeMode)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            self?.refreshEntriesAsync(report: false)
        }
    }

    func isEntryVisibleOnNativeRightBar(_ entry: StatusEntry) -> Bool {
        guard !entry.isOccludedByNotch, entry.frame.y >= -4, entry.frame.y < activeDisplay.barHeight + 8 else {
            return false
        }
        if let sepFrame = separatorService.currentSeparatorFrame() {
            return entry.frame.x >= Double(sepFrame.maxX) - 10 && entry.frame.x >= activeDisplay.notchMaxX - 4
        }
        return entry.frame.x >= activeDisplay.notchMaxX
    }

    /// Applies all staged「常驻右栏」additions, removals, and left-to-right ordering in ONE smooth batch.
    func applyRightBarEdits() {
        guard entryActionTask == nil, let desiredRightIDs = draftRightBarIDs else { return }
        dismissRelaunchHint()

        // Persist any custom drawer order edits from the tucked section right away.
        if let desiredIsland = draftIslandIDs {
            persistCustomIslandOrder(desiredIsland)
        }

        let liveRight = liveRightBarEntries
        let liveRightSet = Set(liveRight.map(\.id))
        let desiredRightSet = Set(desiredRightIDs)
        let byID = Dictionary(uniqueKeysWithValues: visibleEntries.map { ($0.id, $0) })

        let toHide = liveRight.filter { !desiredRightSet.contains($0.id) }
        let toShow = desiredRightIDs.filter { !liveRightSet.contains($0) }.compactMap { byID[$0] }

        isMovingTopBarEntry = true
        ignoreOutsideClickUntil = ContinuousClock.now + .seconds(2)
        let sepFrame = separatorService.currentSeparatorFrame()
        let rightBarMinX = CGFloat(activeDisplay.notchMaxX)
        let screenWidth = CGFloat(activeDisplay.screenFrame.width)

        entryActionTask = Task { [weak self, statusService] in
            self?.islandPanel?.setTemporarilyClickThrough(true)
            defer {
                self?.islandPanel?.setTemporarilyClickThrough(false)
                self?.isMovingTopBarEntry = false
                self?.entryActionTask = nil
                self?.ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(250)
            }

            // 1. Hide removed entries first to free horizontal space on the visible right bar.
            for entry in toHide {
                guard !Task.isCancelled else { return }
                _ = await statusService.teleportEntryAcrossSeparator(
                    entry,
                    toVisibleRightBar: false,
                    separatorFrame: sepFrame,
                    rightBarMinX: rightBarMinX,
                    screenWidth: screenWidth
                )
            }

            // 2. Promote newly added entries onto the visible right bar.
            var relaunchScheduled: [StatusEntry] = []
            for entry in toShow {
                guard !Task.isCancelled else { return }
                let outcome = await statusService.teleportEntryAcrossSeparator(
                    entry,
                    toVisibleRightBar: true,
                    separatorFrame: sepFrame,
                    rightBarMinX: rightBarMinX,
                    screenWidth: screenWidth
                )
                if outcome == .scheduledPreferredPositionOnRelaunch {
                    relaunchScheduled.append(entry)
                }
            }

            // 3. Reconcile exact left-to-right order using minimal weighted LIS-anchored moves.
            let midDiscovery = await statusService.discoverEntries()
            guard !Task.isCancelled, let self else { return }
            let freshByID = Dictionary(uniqueKeysWithValues: midDiscovery.map { ($0.id, $0) })
            let liveMountedDesired = desiredRightIDs
                .compactMap { freshByID[$0] }
                .filter { !$0.isOccludedByNotch && $0.frame.y >= -4 && $0.frame.y < 60 }
            let currentOrder = liveMountedDesired
                .sorted { $0.frame.x < $1.frame.x }
                .map(\.id)
            let widths = Dictionary(uniqueKeysWithValues: liveMountedDesired.map { ($0.id, $0.frame.width) })
            let steps = RightBarOrderPlanner.planMoves(
                currentOrder: currentOrder,
                desiredOrder: desiredRightIDs,
                widths: widths
            )
            for step in steps {
                guard !Task.isCancelled else { return }
                guard let source = freshByID[step.sourceID], let anchor = freshByID[step.anchorID] else { continue }
                _ = await statusService.teleportEntry(source, relativeTo: anchor, placeRight: step.placeRight)
            }

            try? await Task.sleep(for: .milliseconds(160))
            let finalDiscovery = await statusService.discoverEntries()
            guard !Task.isCancelled else { return }
            self.draftRightBarIDs = nil
            self.draftIslandIDs = nil
            self.discoveredEntries = finalDiscovery
            self.reconcile()

            if let firstRelaunch = relaunchScheduled.first {
                let names = relaunchScheduled.map(\.appName).joined(separator: "、")
                self.showRelaunchHint(
                    for: firstRelaunch,
                    message: "「\(names)」被系统顶栏上限卸载，已设为右栏优先"
                )
            }
        }
    }

    func cancelRightBarEdits() {
        activeDraggedEntryID = nil
        draftRightBarIDs = nil
        draftIslandIDs = nil
        syncWindows()
    }

    func showRelaunchHint(for entry: StatusEntry, message: String) {
        pendingRelaunchHint = (entry, message)
        syncWindows()
        relaunchHintDismissTask?.cancel()
        relaunchHintDismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(7))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.pendingRelaunchHint = nil
            self.syncWindows()
        }
    }

    func dismissRelaunchHint() {
        relaunchHintDismissTask?.cancel()
        relaunchHintDismissTask = nil
        if pendingRelaunchHint != nil {
            pendingRelaunchHint = nil
            syncWindows()
        }
    }

    func relaunchAppForPendingHint() {
        guard let entry = pendingRelaunchHint?.entry else { return }
        dismissRelaunchHint()
        let appURL: URL? = if let path = entry.appBundlePath, FileManager.default.fileExists(atPath: path) {
            URL(fileURLWithPath: path)
        } else if let bundleID = entry.bundleIdentifier {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        } else {
            nil
        }
        _ = statusService.quitOwningApp(for: entry)
        guard let appURL else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            try? await Task.sleep(for: .milliseconds(900))
            self?.refreshEntriesAsync(report: false)
        }
    }

    func makeQuickContextMenu() -> NSMenu {
        let target = SeparatorContextMenuTarget(controller: self)
        let menu = target.makeMenu()
        // Keep target alive for the duration of the synchronous menu popup.
        objc_setAssociatedObject(menu, &SeparatorContextMenuTarget.associatedKey, target, .OBJC_ASSOCIATION_RETAIN)
        return menu
    }

    // MARK: - Window & Event-Driven Display Coordination

    func syncWindows() {
        guard !isTerminating else { return }
        let showIsland = !isFullscreenHidden || islandState.isExpanded || activeHUDEvent != nil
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
            }
        }

        let menuHidden = NotchWindowLayout.isMenuBarHiddenForFullscreen(on: activeDisplay.displayID)
        let mouseAtTopEdge = NSEvent.mouseLocation.y >= CGFloat(activeDisplay.screenFrame.y + activeDisplay.screenFrame.height) - 6
        let nextFullscreenHidden = menuHidden && !mouseAtTopEdge && !islandState.isExpanded && !isDragHoveringNotch
        if nextFullscreenHidden != isFullscreenHidden {
            isFullscreenHidden = nextFullscreenHidden
            needsSync = true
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
            refreshHookInstallStatus()
            updateOutsideClickMonitor()
        }
        updateTaskClockIfNeeded()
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
        activeDraggedEntryID = nil
        draftRightBarIDs = nil
        draftIslandIDs = nil
        islandState = .collapsed
        updateTaskClockIfNeeded()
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
        case .task(let summary):
            if rightClick, let anchorView, anchorView.window != nil {
                showTaskBubbleMenu(summary, anchoredTo: anchorView)
            } else if summary.totalActionableCount > 1 {
                taskStore.dismissAllBubbles()
                expand(to: .tasks)
            } else {
                openTaskOrigin(summary.leadTask)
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
        if activeDraggedEntryID != nil {
            finishTrayDrag()
        }
        guard islandState.isExpanded,
              !state.isDrawerPinned,
              !hasPendingRightBarEdits,
              mirroredMenu == nil,
              entryActionTask == nil,
              !isShelfDragOutActive
        else { return }
        if let until = ignoreOutsideClickUntil, ContinuousClock.now < until { return }
        if let islandPanel, islandPanel.frame.contains(appKitPoint) { return }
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
            // If this B-class popover item was pushed off-screen by our own separator, temporarily collapse
            // the separator so the item opens its genuine native popover cleanly, then restore automatically.
            if entry.isOccludedByNotch && !self.isArrangeMode && entry.frame.x < 0 {
                return await self.triggerSeparatorHiddenPopover(for: entry)
            }
            if entry.isOccludedByNotch {
                self.islandPanel?.setTemporarilyClickThrough(true)
                defer { self.islandPanel?.setTemporarilyClickThrough(false) }
                return await self.statusService.triggerOccludedPopoverWithTempReveal(for: entry)
            }
            return await self.statusService.triggerPrimaryAction(for: entry)
        }
    }

    private func triggerSeparatorHiddenPopover(for entry: StatusEntry) async -> TriggerOutcome {
        temporarySeparatorRestoreTask?.cancel()
        separatorService.setHidingLeftItems(false)
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else {
            if !isArrangeMode { separatorService.setHidingLeftItems(true) }
            return .entryNotFound
        }
        islandPanel?.setTemporarilyClickThrough(true)
        let outcome = await statusService.triggerOccludedPopoverWithTempReveal(for: entry)
        islandPanel?.setTemporarilyClickThrough(false)
        scheduleTemporarySeparatorRestore(forPID: entry.pid)
        return outcome
    }

    private func scheduleTemporarySeparatorRestore(forPID pid: pid_t) {
        temporarySeparatorRestoreTask?.cancel()
        temporarySeparatorRestoreTask = Task { [weak self] in
            let clock = ContinuousClock()
            let started = clock.now
            let deadline = started + .seconds(15)
            var sawWindow = false
            while !Task.isCancelled, let self, !self.isArrangeMode, clock.now < deadline {
                do {
                    try await clock.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.isArrangeMode else { return }
                let hasPopover = Self.hasOnScreenPopoverWindow(pid: pid)
                if hasPopover {
                    sawWindow = true
                } else if sawWindow || clock.now >= started + .milliseconds(1_200) {
                    self.separatorService.setHidingLeftItems(true)
                    self.temporarySeparatorRestoreTask = nil
                    return
                }
            }
            if let self, !self.isArrangeMode {
                self.separatorService.setHidingLeftItems(true)
            }
            self?.temporarySeparatorRestoreTask = nil
        }
    }

    private static func hasOnScreenPopoverWindow(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = window[kCGWindowLayer as String] as? Int, (1...102).contains(layer), layer != 25,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) >= 24, (bounds["Height"] ?? 0) >= 20,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return false }
            return true
        }
    }

    func forwardRightClick(for entry: StatusEntry) {
        runEntryAction(for: entry, rightClick: true) { [statusService] in
            await statusService.triggerRightClickOnVisibleItem(for: entry)
        }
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

    func beginTrayDrag(_ id: StatusEntryID) {
        activeDraggedEntryID = id
        if draftRightBarIDs == nil {
            draftRightBarIDs = liveRightBarEntries.map(\.id)
            draftIslandIDs = liveIslandEntries.map(\.id)
        }
    }

    func moveTrayDragToRightBar(at targetID: StatusEntryID?) {
        guard let sourceID = activeDraggedEntryID else { return }
        if draftRightBarIDs == nil {
            draftRightBarIDs = liveRightBarEntries.map(\.id)
            draftIslandIDs = liveIslandEntries.map(\.id)
        }
        var right = draftRightBarIDs ?? []
        var island = draftIslandIDs ?? []

        if let existingIslandIndex = island.firstIndex(of: sourceID) {
            island.remove(at: existingIslandIndex)
        }

        if let targetID {
            guard targetID != sourceID, let targetIndex = right.firstIndex(of: targetID) else { return }
            if let existingRightIndex = right.firstIndex(of: sourceID) {
                guard existingRightIndex != targetIndex else { return }
                right.remove(at: existingRightIndex)
                right.insert(sourceID, at: targetIndex)
            } else {
                right.insert(sourceID, at: targetIndex)
            }
        } else {
            // Only append when entering「常驻右栏」from「灵动岛」; ignore container gaps while already reordering inside the strip.
            guard !right.contains(sourceID) else { return }
            right.append(sourceID)
        }

        draftRightBarIDs = right
        draftIslandIDs = island
        syncWindows()
    }

    func moveTrayDragToIsland(at targetID: StatusEntryID?) {
        guard let sourceID = activeDraggedEntryID else { return }
        if draftRightBarIDs == nil {
            draftRightBarIDs = liveRightBarEntries.map(\.id)
            draftIslandIDs = liveIslandEntries.map(\.id)
        }
        var right = draftRightBarIDs ?? []
        var island = draftIslandIDs ?? []

        let cameFromRightBar: Bool
        if let existingRightIndex = right.firstIndex(of: sourceID) {
            right.remove(at: existingRightIndex)
            cameFromRightBar = true
        } else {
            cameFromRightBar = false
        }

        if let targetID {
            guard targetID != sourceID, let targetIndex = island.firstIndex(of: targetID) else { return }
            if let existingIslandIndex = island.firstIndex(of: sourceID) {
                guard existingIslandIndex != targetIndex else { return }
                island.remove(at: existingIslandIndex)
                island.insert(sourceID, at: targetIndex)
            } else {
                island.insert(sourceID, at: targetIndex)
            }
        } else {
            if cameFromRightBar {
                island.insert(sourceID, at: 0)
            } else if !island.contains(sourceID) {
                island.append(sourceID)
            }
        }

        draftRightBarIDs = right
        draftIslandIDs = island
        syncWindows()
    }

    func finishTrayDrag() {
        activeDraggedEntryID = nil
        if !hasPendingRightBarEdits {
            if let desiredIsland = draftIslandIDs {
                persistCustomIslandOrder(desiredIsland)
            }
            draftRightBarIDs = nil
            draftIslandIDs = nil
            syncWindows()
        }
    }

    private func persistCustomIslandOrder(_ islandOrder: [StatusEntryID]) {
        guard !islandOrder.isEmpty else { return }
        var next = state
        let islandSet = Set(islandOrder)
        let others = next.orderedIDs.filter { !islandSet.contains($0) }
        next.orderedIDs = islandOrder + others
        if next.orderedIDs != state.orderedIDs {
            state = next
            visibleEntries = state.reconcile(discovered: discoveredEntries)
            persistence.save(next)
        }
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

    // MARK: - AI & Terminal Task Capsule (M2)

    func isTaskSourceActive(_ source: TaskSource) -> Bool {
        switch source {
        case .antigravity, .codex:
            return state.isTaskSourceEnabled(source) && (hookInstallStatus[source] ?? false)
        case .terminal:
            return state.isTaskSourceEnabled(.terminal)
        }
    }

    func refreshHookInstallStatus() {
        var next: [TaskSource: Bool] = [:]
        for source in TaskSource.allCases {
            next[source] = taskHookService.isHookInstalled(for: source)
        }
        hookInstallStatus = next
    }

    func toggleTaskSource(_ source: TaskSource) {
        let targetEnabled = !isTaskSourceActive(source)
        hookActionFeedback = nil

        switch source {
        case .antigravity, .codex:
            let ok = taskHookService.setHookInstalled(targetEnabled, for: source)
            refreshHookInstallStatus()
            guard ok else {
                hookActionFeedback = "\(source.displayName) 配置文件 JSON 格式异常，已保护原文件未修改"
                syncWindows()
                return
            }
            reconcile { $0.setTaskSourceEnabled(targetEnabled, for: source) }
            if !targetEnabled {
                taskStore.removeTasks(for: source)
                updateTaskReaperIfNeeded()
                updateTaskClockIfNeeded()
                syncWindows()
            }
        case .terminal:
            reconcile { $0.setTaskSourceEnabled(targetEnabled, for: .terminal) }
            if !targetEnabled {
                taskStore.removeTasks(for: .terminal)
                updateTaskReaperIfNeeded()
                updateTaskClockIfNeeded()
                syncWindows()
            }
        }
    }

    func dismissHookActionFeedback() {
        hookActionFeedback = nil
        syncWindows()
    }

    func copyTerminalTaskSnippet() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(taskHookService.terminalUsageSnippet(), forType: .string)
        didCopyTerminalSnippet = true
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.didCopyTerminalSnippet = false
        }
    }

    func handleIncomingTaskEvent(_ payload: TaskEventPayload) {
        guard taskStore.apply(payload, enabledSources: state.enabledTaskSources) else { return }
        taskNow = Date()
        scheduleTaskBubbleExpirationIfNeeded()
        updateTaskReaperIfNeeded()
        updateTaskClockIfNeeded()
        syncWindows()
    }

    func openTaskOrigin(_ task: TaskRecord) {
        taskStore.dismissBubble(for: task.id)
        scheduleTaskBubbleExpirationIfNeeded()
        syncWindows()

        if let link = task.deepLinkURL, let url = URL(string: link), NSWorkspace.shared.open(url) {
            return
        }
        let bundleID = task.effectiveAppBundleID
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return
        }
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
            app.activate()
        }
    }

    func setTaskBubbleHover(hovered: Bool, closeHovered: Bool) {
        if isHoveringTaskBubble != hovered {
            isHoveringTaskBubble = hovered
        }
        if isHoveringTaskBubbleClose != closeHovered {
            isHoveringTaskBubbleClose = closeHovered
        }
    }

    func dismissActiveTaskBubble() {
        guard let summary = activeTaskBubble else { return }
        taskStore.dismissBubble(for: summary.leadTask.id)
        if activeTaskBubble == nil {
            isHoveringTaskBubble = false
            isHoveringTaskBubbleClose = false
        }
        syncWindows()
    }

    func dismissAllTaskBubbles() {
        taskStore.dismissAllBubbles()
        isHoveringTaskBubble = false
        isHoveringTaskBubbleClose = false
        syncWindows()
    }

    private func showTaskBubbleMenu(_ summary: TaskBubbleSummary, anchoredTo anchor: NSView) {
        let target = TaskBubbleMenuTarget(controller: self, summary: summary)
        let menu = target.makeMenu()
        let y = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        mirroredMenu = menu
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchor)
        }
        mirroredMenu = nil
    }

    func removeTask(id: String) {
        taskStore.removeTask(id: id)
        scheduleTaskBubbleExpirationIfNeeded()
        updateTaskReaperIfNeeded()
        updateTaskClockIfNeeded()
        syncWindows()
    }

    func clearFinishedTasks() {
        taskStore.clearFinished()
        scheduleTaskBubbleExpirationIfNeeded()
        syncWindows()
    }

    private func scheduleTaskBubbleExpirationIfNeeded() {
        taskBubbleExpireTask?.cancel()
        taskBubbleExpireTask = nil
        let now = Date()
        guard let nextExpire = taskStore.nextBubbleExpirationDate(after: now) else { return }
        let wait = max(0.05, nextExpire.timeIntervalSince(now) + 0.05)
        taskBubbleExpireTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(wait))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.scheduleTaskBubbleExpirationIfNeeded()
            self.syncWindows()
        }
    }

    private func updateTaskReaperIfNeeded() {
        guard taskStore.activeRunningCount > 0, !isTerminating else {
            taskReaperTask?.cancel()
            taskReaperTask = nil
            return
        }
        guard taskReaperTask == nil else { return }
        taskReaperTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, !self.isTerminating, self.taskStore.activeRunningCount > 0 {
                do {
                    try await clock.sleep(for: .seconds(30))
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.isTerminating else { return }
                let changed = self.taskStore.pruneStaleRunning(now: Date()) { pid in
                    kill(pid, 0) == 0 || errno == EPERM
                }
                if changed {
                    self.updateTaskClockIfNeeded()
                    self.syncWindows()
                }
            }
            self?.taskReaperTask = nil
        }
    }

    private func updateTaskClockIfNeeded() {
        let shouldTick = islandState.activeTab == .tasks && taskStore.activeRunningCount > 0 && !isTerminating
        guard shouldTick else {
            taskClockTask?.cancel()
            taskClockTask = nil
            return
        }
        guard taskClockTask == nil else { return }
        taskNow = Date()
        taskClockTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, !self.isTerminating,
                  self.islandState.activeTab == .tasks, self.taskStore.activeRunningCount > 0
            {
                do {
                    try await clock.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self.taskNow = Date()
            }
            self?.taskClockTask = nil
        }
    }
}

// MARK: - Separator Right-Click Quick Menu Target

private final class SeparatorContextMenuTarget: NSObject {
    nonisolated(unsafe) static var associatedKey: UInt8 = 0
    private weak var controller: NotchIslandController?

    init(controller: NotchIslandController) {
        self.controller = controller
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        guard let controller else { return menu }
        menu.addItem(item("展开灵动岛", #selector(toggleIsland)))
        let arrangeTitle = controller.isArrangeMode
            ? "完成整理并收起隐藏图标 (⌥⌘B)"
            : "整理右栏：临时展开全部图标 (⌥⌘B)"
        menu.addItem(item(arrangeTitle, #selector(toggleArrange)))
        menu.addItem(.separator())
        menu.addItem(item("系统权限配置窗口…", #selector(openPermissions)))
        menu.addItem(item("偏好设置…", #selector(openSettings)))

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
        menu.addItem(item("退出刘海灵动岛", #selector(quit)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func toggleIsland() { controller?.toggleExpanded() }
    @objc private func toggleArrange() { controller?.toggleArrangeMode() }
    @objc private func openPermissions() { controller?.presentPermissionOnboarding() }
    @objc private func openSettings() { controller?.openSettingsPanel() }
    @objc private func toggleHUD() { controller?.toggleHUDInterception() }
    @objc private func toggleScreenshots() { controller?.toggleAutoCaptureScreenshots() }
    @objc private func toggleLogin() { controller?.toggleLaunchAtLogin() }
    @objc private func quit() { controller?.quitApp() }
}

// MARK: - Task Bubble Quick Context Menu

private final class TaskBubbleMenuTarget: NSObject {
    private weak var controller: NotchIslandController?
    private let summary: TaskBubbleSummary

    init(controller: NotchIslandController, summary: TaskBubbleSummary) {
        self.controller = controller
        self.summary = summary
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("消掉此提醒", #selector(dismissCurrent)))
        if summary.totalActionableCount > 1 {
            menu.addItem(item("消掉全部任务提醒（\(summary.totalActionableCount)）", #selector(dismissAll)))
        }
        menu.addItem(.separator())
        menu.addItem(item("跳转到 \(summary.leadTask.source.displayName)", #selector(openLead)))
        menu.addItem(item("展开任务列表", #selector(openTasksTab)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func dismissCurrent() { controller?.dismissActiveTaskBubble() }
    @objc private func dismissAll() { controller?.dismissAllTaskBubbles() }
    @objc private func openLead() { controller?.openTaskOrigin(summary.leadTask) }
    @objc private func openTasksTab() {
        controller?.dismissAllTaskBubbles()
        controller?.expand(to: .tasks)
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
