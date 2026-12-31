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
    private(set) var isBubbleStackExpanded = false
    private(set) var systemMonitorSnapshot = SystemMonitorSnapshot()
    private(set) var isSystemMonitorDetailOpen = false
    private(set) var systemMonitorPlacementFeedback: String?
    private(set) var systemMonitorFloatingNotice: String?
    private(set) var taskNow = Date()

    struct SystemMonitorSettingsNotice: Equatable {
        let message: String
        let showOrganizeRightBar: Bool
        let showSwitchLeft: Bool
    }

    var systemMonitorSettingsNotice: SystemMonitorSettingsNotice? {
        if let feedback = systemMonitorPlacementFeedback {
            return SystemMonitorSettingsNotice(
                message: feedback,
                showOrganizeRightBar: feedback.contains("右侧"),
                showSwitchLeft: false
            )
        }
        guard state.systemMonitorPlacement.isEnabled else { return nil }
        let currentStatus = systemMonitorSpaceStatus(for: state.systemMonitorPlacement)
        guard !currentStatus.fits else { return nil }
        let isRight = state.systemMonitorPlacement == .rightOfNotch
        let leftFits = isRight && systemMonitorSpaceStatus(for: .leftOfNotch).fits
        return SystemMonitorSettingsNotice(
            message: currentStatus.compactSuppressedMessage,
            showOrganizeRightBar: isRight,
            showSwitchLeft: leftFits
        )
    }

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

    /// All active coexisting notifications (AI/terminal tasks + hidden-app unread badges),
    /// ordered with urgent tasks first and newest arrivals rising to the front of the stack.
    var activeNotificationSnapshot: BubbleStackSnapshot {
        var items: [BubbleNotificationItem] = taskStore
            .actionableBubbleTasks(at: Date())
            .map { .task($0) }

        for pair in unreadApps {
            let dedupKey = Self.unreadDedupKey(for: pair.entry)
            guard !unreadDismissalTracker.isDismissed(key: dedupKey, currentBadge: pair.badge) else { continue }
            let updatedAt = unreadNotificationTracker[dedupKey]?.updatedAt ?? .distantPast
            items.append(.unread(UnreadAppBubbleItem(
                entryID: pair.entry.id,
                dedupKey: dedupKey,
                appName: pair.entry.appName,
                badge: pair.badge,
                updatedAt: updatedAt
            )))
        }

        return BubbleStackSnapshot(items: items)
    }

    /// Active key-node AI/terminal task summary (retained for quick lookup).
    var activeTaskBubble: TaskBubbleSummary? {
        taskStore.activeBubbleSummary(at: Date())
    }

    /// Active liquid bubble state beneath the physical notch:
    /// - Transient 1.65s system HUD temporarily replaces notifications, then restores them cleanly.
    /// - Otherwise, coexisting tasks and hidden-app unread notifications share a single stackable bubble row.
    var activeBuddingBubble: BuddingBubble? {
        guard !islandState.isExpanded else { return nil }
        if let hud = activeHUDEvent {
            return .hud(hud)
        }
        let snapshot = activeNotificationSnapshot
        guard !snapshot.isEmpty else { return nil }
        return .notifications(snapshot)
    }

    private static func unreadDedupKey(for entry: StatusEntry) -> String {
        entry.appBundlePath ?? entry.bundleIdentifier ?? entry.id.rawValue
    }

    private func updateUnreadNotificationTracker(now: Date = Date()) {
        var activeKeys: Set<String> = []
        var liveBadgesByKey: [String: NotificationBadge] = [:]
        for pair in unreadApps {
            let key = Self.unreadDedupKey(for: pair.entry)
            activeKeys.insert(key)
            liveBadgesByKey[key] = pair.badge
        }
        let resurfacedKeys = unreadDismissalTracker.reconcile(liveBadges: liveBadgesByKey)

        for pair in unreadApps {
            let key = Self.unreadDedupKey(for: pair.entry)
            if let existing = unreadNotificationTracker[key] {
                let increased = pair.badge.numericValue > existing.badge.numericValue
                    || (existing.badge == .dot && pair.badge.numericValue > 0)
                    || resurfacedKeys.contains(key)
                unreadNotificationTracker[key] = (
                    badge: pair.badge,
                    updatedAt: increased ? now : existing.updatedAt
                )
            } else {
                unreadNotificationTracker[key] = (badge: pair.badge, updatedAt: now)
            }
        }
        unreadNotificationTracker = unreadNotificationTracker.filter { activeKeys.contains($0.key) }
    }

    var isLaunchAtLoginEnabled: Bool {
        loginItemService.isEnabled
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
                bodyHeight = TrayTabView.preferencesHeight(
                    showMonitorMetrics: state.systemMonitorPlacement.isEnabled,
                    showMonitorNotice: systemMonitorSettingsNotice != nil
                )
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
    @ObservationIgnored private let taskServer: any TaskEventServing
    @ObservationIgnored private let taskHookService: any TaskHookManaging
    @ObservationIgnored private let taskSessionIntegrations: [TaskSource: any TaskSessionIntegrating]
    @ObservationIgnored private let systemMonitorService: (any SystemMonitoring)?
    @ObservationIgnored private let loginItemService = LoginItemService()

    @ObservationIgnored private weak var islandPanel: NotchIslandPanel?
    @ObservationIgnored private weak var systemMonitorPanel: SystemMonitorPanel?
    @ObservationIgnored private var permissionWindow: PermissionOnboardingWindow?

    private var cachedSeparatorRightX: Double?
    private var cachedVisibleRightBarLeftEdge: Double?
    @ObservationIgnored private var isSystemAsleep = false
    @ObservationIgnored private var discoveredEntries: [StatusEntry] = []
    @ObservationIgnored private var discoveryTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryGeneration: UInt64 = 0
    @ObservationIgnored private var incrementalCommitGenerations: [pid_t: UInt64] = [:]
    @ObservationIgnored private var pidProbeTasks: [pid_t: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var expandedMenuBarWatchTask: Task<Void, Never>?
    @ObservationIgnored private var rightBarBoundaryFollowUpTask: Task<Void, Never>?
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
    @ObservationIgnored private var separatorBoundaryRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var isTemporarySeparatorRevealed = false
    @ObservationIgnored private var temporarySeparatorRevealPID: pid_t?
    @ObservationIgnored private var relaunchHintDismissTask: Task<Void, Never>?
    @ObservationIgnored private var outsideClickMonitor: Any?
    @ObservationIgnored private var lastTriggeredEntryPID: pid_t?
    @ObservationIgnored private var lastTriggeredEntryAppBundlePath: String?
    @ObservationIgnored private var ignoreOutsideClickUntil: ContinuousClock.Instant?
    @ObservationIgnored private var mirroredMenu: NSMenu?
    @ObservationIgnored private var unreadNotificationTracker: [String: (badge: NotificationBadge, updatedAt: Date)] = [:]
    @ObservationIgnored private var unreadDismissalTracker = UnreadBubbleDismissalTracker()
    @ObservationIgnored private var titleResolutionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var arrivalSessionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingArrivalSessionChecks: Set<String> = []
    @ObservationIgnored private var activeSessionWatchTask: Task<Void, Never>?
    @ObservationIgnored private var foregroundBadgeWatchTask: Task<Void, Never>?
    @ObservationIgnored private var monitorFeedbackDismissTask: Task<Void, Never>?
    @ObservationIgnored private var monitorFloatingNoticeDismissTask: Task<Void, Never>?
    @ObservationIgnored private var sessionFocusTask: Task<Void, Never>?
    @ObservationIgnored private var menuBarEdgeTask: Task<Void, Never>?
    @ObservationIgnored private var foregroundLeftMenuRightEdge: Double?
    @ObservationIgnored private var isShelfDragOutActive = false
    @ObservationIgnored private var isTerminating = false

    @ObservationIgnored private lazy var workspaceMonitor = WorkspaceEventMonitor(
        onProcessDelta: { [weak self] delta in self?.handleProcessLifecycleDelta(delta) },
        onActivate: { [weak self] in
            self?.refreshActiveDisplayAndFullscreen()
            self?.refreshBadgesAsync()
            self?.updateForegroundBadgeWatcherIfNeeded()
            self?.refreshForegroundMenuBarEdgeAsync()
            self?.reconcileActiveSessionTaskBubblesAsync()
            self?.updateActiveSessionWatcherIfNeeded()
        },
        onSpaceChange: { [weak self] in
            self?.refreshActiveDisplayAndFullscreen()
            self?.refreshForegroundMenuBarEdgeAsync()
            self?.reconcileActiveSessionTaskBubblesAsync()
        },
        onSleepStateChange: { [weak self] asleep in
            self?.handleSleepStateChange(asleep)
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
        taskServer: any TaskEventServing,
        taskHookService: any TaskHookManaging,
        taskSessionIntegrations: [any TaskSessionIntegrating] = [],
        systemMonitorService: (any SystemMonitoring)? = nil
    ) {
        self.statusService = statusService
        self.persistence = persistence
        self.badgeService = badgeService
        self.separatorService = separatorService
        self.hudService = hudService
        self.fileShelfService = fileShelfService
        self.taskServer = taskServer
        self.taskHookService = taskHookService
        self.taskSessionIntegrations = Dictionary(
            uniqueKeysWithValues: taskSessionIntegrations.map { ($0.source, $0) }
        )
        self.systemMonitorService = systemMonitorService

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

        separatorService.onRequestContextMenu = { [weak self] in self?.makeQuickContextMenu() }
        hudService.onHUDEvent = { [weak self] event in self?.presentHUDEvent(event) }
        fileShelfService.onAutoCapturedFile = { [weak self] url in self?.handleAutoCapturedScreenshot(url) }
        taskServer.onTaskEvent = { [weak self] payload in self?.handleIncomingTaskEvent(payload) }
        systemMonitorService?.onSnapshot = { [weak self] snapshot in
            self?.handleSystemMonitorSnapshot(snapshot)
        }
    }

    func connect(islandPanel: NotchIslandPanel, systemMonitorPanel: SystemMonitorPanel? = nil) {
        self.islandPanel = islandPanel
        self.systemMonitorPanel = systemMonitorPanel
        syncWindows()
    }

    func start() {
        workspaceMonitor.start()
        separatorService.start { [weak self] in
            guard let self else { return }
            let previousBoundary = self.cachedSeparatorRightX
            let previousVisibleLeft = self.cachedVisibleRightBarLeftEdge
            self.refreshSeparatorBoundaryCache()
            if self.cachedSeparatorRightX != previousBoundary || self.cachedVisibleRightBarLeftEdge != previousVisibleLeft {
                self.refreshBadgesAsync()
                self.syncSystemMonitorWindow()
            }
            // ControlCenter takes ~150-220ms after `statusItem.length = 10_000` to push hidden items
            // off-screen; schedule a brief settle re-check so System Monitor space checks never stay stale.
            self.scheduleSeparatorBoundaryRecovery()
        }
        refreshHookInstallStatus()
        taskServer.start()
        refreshEntriesAsync()
        startBadgeMonitor()
        syncSystemMonitorService()
        refreshForegroundMenuBarEdgeAsync()
        refreshActiveDisplayAndFullscreen(forceSync: true)
        fileShelfService.setAutoCaptureScreenshots(state.autoCaptureScreenshots)
        if !isAccessibilityTrusted {
            presentPermissionOnboarding()
        }
    }

    func handleScreenParametersChanged() {
        refreshSeparatorBoundaryCache()
        refreshForegroundMenuBarEdgeAsync()
        refreshActiveDisplayAndFullscreen(forceSync: true)
        refreshEntriesAsync()
    }

    func prepareToTerminate() async {
        isTerminating = true
        workspaceMonitor.stop()
        separatorService.stop()
        hudService.stop()
        fileShelfService.stop()
        taskServer.stop()
        systemMonitorService?.stop()
        systemMonitorPanel?.closeDetailPopover()
        systemMonitorPanel?.closeNoticePopover()
        stopOutsideClickMonitor()
        permissionWindow?.dismissWindow()
        hudDismissTask?.cancel()
        taskBubbleExpireTask?.cancel()
        taskReaperTask?.cancel()
        taskClockTask?.cancel()
        copyResetTask?.cancel()
        fullscreenPeekTask?.cancel()
        temporarySeparatorRestoreTask?.cancel()
        temporarySeparatorRestoreTask = nil
        separatorBoundaryRecoveryTask?.cancel()
        separatorBoundaryRecoveryTask = nil
        isTemporarySeparatorRevealed = false
        temporarySeparatorRevealPID = nil
        relaunchHintDismissTask?.cancel()
        discoveryTask?.cancel()
        cancelAllPIDProbeTasks()
        expandedMenuBarWatchTask?.cancel()
        expandedMenuBarWatchTask = nil
        rightBarBoundaryFollowUpTask?.cancel()
        rightBarBoundaryFollowUpTask = nil
        badgeMonitorTask?.cancel()
        badgeRefreshTask?.cancel()
        foregroundBadgeWatchTask?.cancel()
        foregroundBadgeWatchTask = nil
        sessionFocusTask?.cancel()
        menuBarEdgeTask?.cancel()
        activeSessionWatchTask?.cancel()
        monitorFeedbackDismissTask?.cancel()
        monitorFloatingNoticeDismissTask?.cancel()
        for task in titleResolutionTasks.values { task.cancel() }
        titleResolutionTasks.removeAll()
        for task in arrivalSessionTasks.values { task.cancel() }
        arrivalSessionTasks.removeAll()

        let retained = Set(shelfItems.filter(\.isPinned).map(\.id))
        fileShelfService.cleanupEphemeralFiles(except: retained)

        await entryActionTask?.value
        await statusService.waitForTemporaryRevealRestoration()
    }

    // MARK: - Native Menu Bar Separator

    private func refreshSeparatorBoundaryCache() {
        // Never overwrite steady-state right-bar bounds while our separator is temporarily narrowed
        // to reveal a hidden popover—doing so would poison System Monitor space checks.
        guard !isTemporarySeparatorRevealed else { return }
        let rightX = separatorService.currentSeparatorFrame().map { Double($0.maxX) }
        if cachedSeparatorRightX != rightX {
            cachedSeparatorRightX = rightX
        }
        let screenMaxX = activeDisplay.screenFrame.x + activeDisplay.screenFrame.width
        let visibleLeft = systemMonitorService?.measureVisibleRightBarLeftEdge(
            notchMaxX: activeDisplay.notchMaxX,
            screenMaxX: screenMaxX
        )
        if cachedVisibleRightBarLeftEdge != visibleLeft {
            cachedVisibleRightBarLeftEdge = visibleLeft
        }
    }

    private func isEntryVisibleOnNativeRightBar(_ entry: StatusEntry) -> Bool {
        guard !entry.isOccludedByNotch, entry.frame.y >= -4, entry.frame.y < activeDisplay.barHeight + 8 else {
            return false
        }
        if let cachedSeparatorRightX {
            return entry.frame.x >= cachedSeparatorRightX - 10 && entry.frame.x >= activeDisplay.notchMaxX - 4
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
            let scanStartGen = self.nextDiscoveryGeneration()
            let finalDiscovery = await statusService.discoverEntries()
            guard !Task.isCancelled else { return }
            self.draftRightBarIDs = nil
            self.draftIslandIDs = nil
            self.commitFullDiscovery(finalDiscovery, scanStartGeneration: scanStartGen)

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
            self?.refreshEntriesAsync()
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
        let bubble = activeBuddingBubble
        let canKeepStackExpanded: Bool = if case .notifications(let snapshot) = bubble {
            snapshot.isStackable
        } else {
            false
        }
        if isBubbleStackExpanded && !canKeepStackExpanded {
            isBubbleStackExpanded = false
            updateOutsideClickMonitor()
        }
        let showIsland = !isFullscreenHidden || islandState.isExpanded || activeHUDEvent != nil
        islandPanel?.update(
            geometry: activeDisplay,
            state: islandState,
            bubble: bubble,
            bubbleStackExpanded: isBubbleStackExpanded,
            preferredDrawerWidth: preferredDrawerWidth,
            preferredDrawerHeight: preferredDrawerHeight,
            dragHovering: isDragHoveringNotch,
            visible: showIsland
        )
        syncSystemMonitorWindow()
    }

    // MARK: - Built-In System Monitor Capsule

    private func syncSystemMonitorService() {
        guard let systemMonitorService else { return }
        if state.systemMonitorPlacement.isEnabled && !isSystemAsleep && !isFullscreenHidden && !isTerminating {
            systemMonitorService.updateEnabledMetrics(state.enabledSystemMonitorMetrics)
            systemMonitorService.start(enabledMetrics: state.enabledSystemMonitorMetrics)
        } else {
            systemMonitorService.stop()
            if isSystemMonitorDetailOpen {
                isSystemMonitorDetailOpen = false
                updateOutsideClickMonitor()
            }
        }
    }

    private func handleSystemMonitorSnapshot(_ snapshot: SystemMonitorSnapshot) {
        guard !isTerminating else { return }
        let prevHasTemp = systemMonitorSnapshot.temperatureCelsius != nil
        let prevHeat = systemMonitorSnapshot.overallHeat(enabledMetrics: state.enabledSystemMonitorMetrics)
        systemMonitorSnapshot = snapshot

        let nextHasTemp = snapshot.temperatureCelsius != nil
        let nextHeat = snapshot.overallHeat(enabledMetrics: state.enabledSystemMonitorMetrics)
        if prevHasTemp != nextHasTemp || prevHeat != nextHeat {
            syncSystemMonitorWindow()
        }
    }

    private func refreshForegroundMenuBarEdgeAsync() {
        guard state.systemMonitorPlacement == .leftOfNotch,
              !isSystemAsleep,
              !isTerminating,
              let systemMonitorService
        else {
            menuBarEdgeTask?.cancel()
            menuBarEdgeTask = nil
            foregroundLeftMenuRightEdge = nil
            return
        }
        let screenMinX = activeDisplay.screenFrame.x
        let notchMinX = activeDisplay.notchMinX
        menuBarEdgeTask?.cancel()
        menuBarEdgeTask = Task(priority: .utility) { [weak self, systemMonitorService] in
            let edge = await systemMonitorService.measureForegroundMenuBarRightEdge(
                screenMinX: screenMinX,
                notchMinX: notchMinX
            )
            guard !Task.isCancelled, let self else { return }
            self.menuBarEdgeTask = nil
            if self.foregroundLeftMenuRightEdge != edge {
                self.foregroundLeftMenuRightEdge = edge
                self.syncSystemMonitorWindow()
            }
        }
    }

    func systemMonitorSpaceStatus(for placement: SystemMonitorPlacement) -> SystemMonitorSpaceStatus {
        let capsuleWidth = Double(
            SystemMonitorCapsuleView.preferredWidth(
                metrics: state.enabledSystemMonitorMetrics,
                hasTemperatureReading: systemMonitorSnapshot.temperatureCelsius != nil
            )
        )
        let screenMinX = activeDisplay.screenFrame.x
        let screenMaxX = activeDisplay.screenFrame.x + activeDisplay.screenFrame.width

        var rightOccupied: Double?
        if placement == .rightOfNotch {
            if let sep = cachedSeparatorRightX, sep > activeDisplay.notchMinX {
                rightOccupied = sep
            }
            if let liveRight = cachedVisibleRightBarLeftEdge {
                rightOccupied = rightOccupied.map { min($0, liveRight) } ?? liveRight
            }
        }

        return SystemMonitorSpaceStatus.evaluate(
            placement: placement,
            screenMinX: screenMinX,
            screenMaxX: screenMaxX,
            notchMinX: activeDisplay.notchMinX,
            notchMaxX: activeDisplay.notchMaxX,
            capsuleWidth: capsuleWidth,
            leftOccupiedRightEdge: foregroundLeftMenuRightEdge,
            rightOccupiedLeftEdge: rightOccupied
        )
    }

    private func isSystemMonitorSuppressed() -> Bool {
        guard state.systemMonitorPlacement.isEnabled else { return true }
        if isFullscreenHidden || islandState.isExpanded || isDragHoveringNotch {
            return true
        }
        return !systemMonitorSpaceStatus(for: state.systemMonitorPlacement).fits
    }

    private func syncSystemMonitorWindow() {
        guard !isTerminating else { return }
        let suppressed = isSystemMonitorSuppressed()
        if suppressed && isSystemMonitorDetailOpen {
            isSystemMonitorDetailOpen = false
            updateOutsideClickMonitor()
        }
        systemMonitorPanel?.update(
            geometry: activeDisplay,
            placement: state.systemMonitorPlacement,
            enabledMetrics: state.enabledSystemMonitorMetrics,
            snapshot: systemMonitorSnapshot,
            suppressed: suppressed,
            detailOpen: isSystemMonitorDetailOpen,
            hasDetailFeedback: systemMonitorPlacementFeedback != nil,
            floatingNotice: systemMonitorFloatingNotice
        )
    }

    func setSystemMonitorPlacement(_ placement: SystemMonitorPlacement) {
        if placement == .off {
            clearSystemMonitorPlacementFeedback()
            reconcile { $0.systemMonitorPlacement = .off }
            isSystemMonitorDetailOpen = false
            updateOutsideClickMonitor()
            syncSystemMonitorService()
            syncWindows()
            return
        }

        if placement == .rightOfNotch {
            refreshSeparatorBoundaryCache()
        }
        let space = systemMonitorSpaceStatus(for: placement)
        guard space.fits else {
            showSystemMonitorPlacementRefusal(space.refusalMessage)
            return
        }

        clearSystemMonitorPlacementFeedback()
        reconcile { $0.systemMonitorPlacement = placement }
        syncSystemMonitorService()
        refreshForegroundMenuBarEdgeAsync()
        syncWindows()
    }

    private func showSystemMonitorPlacementRefusal(_ message: String) {
        systemMonitorPlacementFeedback = message
        monitorFeedbackDismissTask?.cancel()
        monitorFeedbackDismissTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(5.5))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.systemMonitorPlacementFeedback = nil
            self.syncWindows()
        }

        if !isSettingsExpanded && !isSystemMonitorDetailOpen {
            systemMonitorFloatingNotice = message
            monitorFloatingNoticeDismissTask?.cancel()
            monitorFloatingNoticeDismissTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(4.2))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.systemMonitorFloatingNotice = nil
                self.syncSystemMonitorWindow()
            }
        }
        syncWindows()
    }

    private func clearSystemMonitorPlacementFeedback() {
        monitorFeedbackDismissTask?.cancel()
        monitorFeedbackDismissTask = nil
        monitorFloatingNoticeDismissTask?.cancel()
        monitorFloatingNoticeDismissTask = nil
        systemMonitorPlacementFeedback = nil
        systemMonitorFloatingNotice = nil
    }

    func dismissSystemMonitorFloatingNotice() {
        monitorFloatingNoticeDismissTask?.cancel()
        monitorFloatingNoticeDismissTask = nil
        if systemMonitorFloatingNotice != nil {
            systemMonitorFloatingNotice = nil
            syncSystemMonitorWindow()
        }
    }

    func openTrayToOrganizeRightBar() {
        clearSystemMonitorPlacementFeedback()
        isSettingsExpanded = false
        expand(to: .tray)
    }

    func toggleSystemMonitorMetric(_ metric: SystemMonitorMetric) {
        clearSystemMonitorPlacementFeedback()
        reconcile { $0.toggleSystemMonitorMetric(metric) }
        systemMonitorService?.updateEnabledMetrics(state.enabledSystemMonitorMetrics)
        syncWindows()
    }

    func toggleSystemMonitorDetail() {
        if isSystemMonitorDetailOpen {
            closeSystemMonitorDetail()
        } else {
            guard state.systemMonitorPlacement.isEnabled && !isSystemMonitorSuppressed() else { return }
            isBubbleStackExpanded = false
            isSystemMonitorDetailOpen = true
            ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(160)
            updateOutsideClickMonitor()
            syncWindows()
        }
    }

    func closeSystemMonitorDetail() {
        guard isSystemMonitorDetailOpen else { return }
        isSystemMonitorDetailOpen = false
        updateOutsideClickMonitor()
        syncSystemMonitorWindow()
    }

    func showSystemMonitorContextMenu(anchoredTo anchor: NSView, capsuleRect: CGRect) {
        refreshSeparatorBoundaryCache()
        let target = SystemMonitorContextMenuTarget(controller: self)
        let menu = target.makeMenu()
        let y = anchor.isFlipped ? capsuleRect.maxY + 4 : capsuleRect.minY - 4
        mirroredMenu = menu
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: capsuleRect.minX, y: y), in: anchor)
        }
        mirroredMenu = nil
    }

    private func refreshActiveDisplayAndFullscreen(forceSync: Bool = false) {
        guard !isSystemAsleep, !isTerminating else { return }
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
            syncSystemMonitorService()
            needsSync = true
        }

        updateFullscreenPeekWatcher(active: menuHidden)

        if needsSync {
            syncWindows()
        }
    }

    private func updateFullscreenPeekWatcher(active: Bool) {
        guard active, !isSystemAsleep, !isTerminating else {
            fullscreenPeekTask?.cancel()
            fullscreenPeekTask = nil
            return
        }
        guard fullscreenPeekTask == nil else { return }
        fullscreenPeekTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .milliseconds(700))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.refreshActiveDisplayAndFullscreen()
            }
        }
    }

    private func handleSleepStateChange(_ asleep: Bool) {
        guard asleep != isSystemAsleep, !isTerminating else { return }
        isSystemAsleep = asleep
        if asleep {
            cancelAllPIDProbeTasks()
            expandedMenuBarWatchTask?.cancel()
            expandedMenuBarWatchTask = nil
            temporarySeparatorRestoreTask?.cancel()
            temporarySeparatorRestoreTask = nil
            separatorBoundaryRecoveryTask?.cancel()
            separatorBoundaryRecoveryTask = nil
            if isTemporarySeparatorRevealed {
                isTemporarySeparatorRevealed = false
                temporarySeparatorRevealPID = nil
                separatorService.setHidingLeftItems(true)
            }
            rightBarBoundaryFollowUpTask?.cancel()
            rightBarBoundaryFollowUpTask = nil
            badgeMonitorTask?.cancel()
            badgeMonitorTask = nil
            badgeRefreshTask?.cancel()
            badgeRefreshTask = nil
            foregroundBadgeWatchTask?.cancel()
            foregroundBadgeWatchTask = nil
            menuBarEdgeTask?.cancel()
            menuBarEdgeTask = nil
            activeSessionWatchTask?.cancel()
            activeSessionWatchTask = nil
            isSystemMonitorDetailOpen = false
            clearSystemMonitorPlacementFeedback()
            syncSystemMonitorService()
            updateFullscreenPeekWatcher(active: false)
        } else {
            refreshActiveDisplayAndFullscreen(forceSync: true)
            refreshEntriesAsync()
            startBadgeMonitor()
            refreshBadgesAsync()
            updateForegroundBadgeWatcherIfNeeded()
            syncSystemMonitorService()
            refreshForegroundMenuBarEdgeAsync()
            updateActiveSessionWatcherIfNeeded()
            updateExpandedMenuBarWatcherIfNeeded()
        }
    }

    // MARK: - Click-to-Expand, Drag-to-Shelf & Smart Direct Bubble Click

    func expand(to tab: DrawerTab? = nil) {
        let targetTab = tab ?? islandState.activeTab ?? .tray
        let wasExpanded = islandState.isExpanded
        isBubbleStackExpanded = false
        isSystemMonitorDetailOpen = false
        islandState = .expanded(targetTab)
        if !wasExpanded {
            ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(220)
            refreshEntriesAsync()
            refreshBadgesAsync()
            refreshHookInstallStatus()
            updateOutsideClickMonitor()
        }
        updateExpandedMenuBarWatcherIfNeeded()
        updateTaskClockIfNeeded()
        syncWindows()
    }

    func selectTab(_ tab: DrawerTab) {
        isSettingsExpanded = false
        expand(to: tab)
    }

    func handleCancelOperation() {
        if islandState.isExpanded {
            collapseNow()
        } else if isSystemMonitorDetailOpen {
            closeSystemMonitorDetail()
        } else if systemMonitorFloatingNotice != nil {
            dismissSystemMonitorFloatingNotice()
        } else if isBubbleStackExpanded {
            collapseBubbleStack()
        }
    }

    func setBubbleStackExpanded(_ expanded: Bool) {
        let canExpand: Bool = if case .notifications(let snapshot) = activeBuddingBubble {
            snapshot.isStackable
        } else {
            false
        }
        let next = expanded && canExpand
        guard isBubbleStackExpanded != next else { return }
        isBubbleStackExpanded = next
        if next {
            ignoreOutsideClickUntil = ContinuousClock.now + .milliseconds(160)
        }
        updateOutsideClickMonitor()
        syncWindows()
    }

    func collapseBubbleStack() {
        guard isBubbleStackExpanded else { return }
        isBubbleStackExpanded = false
        updateOutsideClickMonitor()
        syncWindows()
    }

    func collapseNow() {
        guard islandState.isExpanded else { return }
        isSettingsExpanded = false
        isDragHoveringNotch = false
        stopOutsideClickMonitor()
        mirroredMenu?.cancelTracking()
        statusService.restoreTemporaryReveal()
        lastTriggeredEntryPID = nil
        lastTriggeredEntryAppBundlePath = nil
        activeDraggedEntryID = nil
        draftRightBarIDs = nil
        draftIslandIDs = nil
        islandState = .collapsed
        if isTemporarySeparatorRevealed {
            let stillShowingPopover = temporarySeparatorRevealPID.map {
                Self.hasOnScreenPopoverWindow(pid: $0)
            } ?? false
            if !stillShowingPopover {
                restoreTemporarySeparatorIfNeeded()
            }
        } else {
            refreshSeparatorBoundaryCache()
        }
        updateExpandedMenuBarWatcherIfNeeded()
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

    /// Direct click on the transient HUD bubble (volume toggles mute; brightness/backlight opens tray).
    func handleHUDBubbleClicked() {
        guard case .hud(let event) = activeBuddingBubble else {
            expand(to: .tray)
            return
        }
        if event.kind == .volume, let mutedEvent = hudService.toggleVolumeMute() {
            presentHUDEvent(mutedEvent)
        } else {
            expand(to: .tray)
        }
    }

    /// Click on the collapsed multi-bubble stack:
    /// - Left-click fans all bubbles out horizontally beneath the notch
    /// - Right-click pops a unified quick menu listing every active notification
    func handleCollapsedStackClicked(anchorView: NSView?, rightClick: Bool) {
        guard case .notifications(let snapshot) = activeBuddingBubble, !snapshot.isEmpty else {
            expand(to: .tray)
            return
        }
        if rightClick, let anchorView, anchorView.window != nil {
            showNotificationListMenu(snapshot.items, includeDismissAllTasks: true, anchoredTo: anchorView)
        } else if snapshot.isStackable {
            setBubbleStackExpanded(true)
        } else if let sole = snapshot.items.first {
            handleNotificationItemClicked(sole, anchorView: anchorView, rightClick: false)
        }
    }

    /// Direct click on an individual notification bubble (either solo or inside the horizontally expanded fan).
    func handleNotificationItemClicked(_ item: BubbleNotificationItem, anchorView: NSView?, rightClick: Bool) {
        switch item {
        case .task(let task):
            if rightClick, let anchorView, anchorView.window != nil {
                showSingleTaskBubbleMenu(task, anchoredTo: anchorView)
            } else {
                collapseBubbleStack()
                openTaskOrigin(task)
            }
        case .unread(let app):
            guard let entry = visibleEntries.first(where: { $0.id == app.entryID }) else {
                collapseBubbleStack()
                expand(to: .tray)
                return
            }
            if rightClick, let anchorView, anchorView.window != nil {
                showSingleUnreadBubbleMenu(entry: entry, badge: app.badge, anchoredTo: anchorView)
            } else {
                collapseBubbleStack()
                openOwningApplication(for: entry)
            }
        }
    }

    /// Click on the trailing `+N` overflow bubble in the horizontally expanded row.
    func handleOverflowBubbleClicked(_ items: [BubbleNotificationItem], anchorView: NSView?) {
        guard !items.isEmpty else { return }
        if let anchorView, anchorView.window != nil {
            showNotificationListMenu(items, includeDismissAllTasks: false, anchoredTo: anchorView)
        } else if let first = items.first {
            handleNotificationItemClicked(first, anchorView: nil, rightClick: false)
        }
    }

    func icon(forEntryID id: StatusEntryID) -> NSImage? {
        guard let entry = visibleEntries.first(where: { $0.id == id }) else { return nil }
        return icon(for: entry)
    }

    func openOwningApplication(for entry: StatusEntry) {
        defer {
            refreshBadgesAsync()
            updateForegroundBadgeWatcherIfNeeded()
        }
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

    private func showNotificationListMenu(
        _ items: [BubbleNotificationItem],
        includeDismissAllTasks: Bool,
        anchoredTo anchor: NSView
    ) {
        let target = NotificationStackMenuTarget(controller: self)
        let menu = target.makeMenu(for: items, includeDismissAllTasks: includeDismissAllTasks)
        let y = anchor.isFlipped ? anchor.bounds.maxY + 4 : anchor.bounds.minY - 4
        mirroredMenu = menu
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: anchor)
        }
        mirroredMenu = nil
    }

    private func showSingleUnreadBubbleMenu(entry: StatusEntry, badge: NotificationBadge, anchoredTo anchor: NSView) {
        let target = UnreadBubbleMenuTarget(controller: self)
        let menu = target.makeMenu(for: [(entry: entry, badge: badge)])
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
        let shouldMonitorDrawer = islandState.isExpanded && !state.isDrawerPinned
        let shouldMonitorBubbles = !islandState.isExpanded && isBubbleStackExpanded
        let shouldMonitorMonitorDetail = isSystemMonitorDetailOpen
        guard (shouldMonitorDrawer || shouldMonitorBubbles || shouldMonitorMonitorDetail) && !isTerminating else {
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
        if isSystemMonitorDetailOpen {
            if let until = ignoreOutsideClickUntil, ContinuousClock.now < until { return }
            if mirroredMenu == nil,
               !(systemMonitorPanel?.containsPointInSelfOrDetail(appKitPoint) ?? false)
            {
                closeSystemMonitorDetail()
            }
            if !islandState.isExpanded && !isBubbleStackExpanded {
                return
            }
        }
        if !islandState.isExpanded {
            guard isBubbleStackExpanded, mirroredMenu == nil else { return }
            if let until = ignoreOutsideClickUntil, ContinuousClock.now < until { return }
            collapseBubbleStack()
            return
        }
        guard islandState.isExpanded,
              !state.isDrawerPinned,
              !hasPendingRightBarEdits,
              mirroredMenu == nil,
              entryActionTask == nil,
              !isShelfDragOutActive
        else { return }
        if let until = ignoreOutsideClickUntil, ContinuousClock.now < until { return }
        if let islandPanel, islandPanel.containsInteractivePoint(atScreenPoint: appKitPoint) { return }
        if isClickOnMenuOrTriggeredPopover(appKitPoint: appKitPoint) { return }
        collapseNow()
    }

    private func isClickOnMenuOrTriggeredPopover(appKitPoint: NSPoint) -> Bool {
        let primaryBounds = CGDisplayBounds(CGMainDisplayID())
        let primaryHeight = primaryBounds.height
        let quartzPoint = CGPoint(x: appKitPoint.x, y: primaryHeight - appKitPoint.y)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let ownPID = ProcessInfo.processInfo.processIdentifier

        var ignoredOwnWindows: Set<Int> = []
        if let islandPanel {
            ignoredOwnWindows.insert(islandPanel.windowNumber)
        }
        if let systemMonitorPanel, !systemMonitorPanel.containsPointInSelfOrDetail(appKitPoint) {
            ignoredOwnWindows.insert(systemMonitorPanel.windowNumber)
        }

        var hits: [ScreenWindowHit] = []
        var bundlePathsByPID: [pid_t: String?] = [:]
        for window in windows {
            guard let boundsDict = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = boundsDict["X"], let y = boundsDict["Y"],
                  let w = boundsDict["Width"], let h = boundsDict["Height"],
                  w > 0, h > 0
            else { continue }
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0 else { continue }
            let rect = CGRect(x: x, y: y, width: w, height: h)
            guard rect.contains(quartzPoint) else { continue }
            let pid = window[kCGWindowOwnerPID as String] as? pid_t ?? -1
            let winNum = window[kCGWindowNumber as String] as? Int ?? -1
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            let ownerName = window[kCGWindowOwnerName as String] as? String
            let appPath: String?
            if let cached = bundlePathsByPID[pid] {
                appPath = cached
            } else {
                let resolved = pid > 0 ? NSRunningApplication(processIdentifier: pid)?.bundleURL?.path : nil
                bundlePathsByPID[pid] = resolved
                appPath = resolved
            }
            hits.append(ScreenWindowHit(
                windowNumber: winNum,
                ownerPID: pid,
                ownerAppBundlePath: appPath,
                ownerName: ownerName,
                layer: layer,
                width: Double(w),
                height: Double(h),
                alpha: alpha
            ))
        }

        return OutsideClickClassifier.shouldKeepDrawerOpen(
            windowsUnderPoint: hits,
            ownPID: ownPID,
            ignoredOwnWindowNumbers: ignoredOwnWindows,
            triggeredPID: lastTriggeredEntryPID,
            triggeredAppBundlePath: lastTriggeredEntryAppBundlePath,
            screenWidth: activeDisplay.screenFrame.width,
            screenHeight: activeDisplay.screenFrame.height
        )
    }

    // MARK: - Settings & Accessibility-Only Permission Onboarding

    func toggleDrawerPinned() {
        reconcile { $0.isDrawerPinned.toggle() }
        updateOutsideClickMonitor()
    }

    func toggleSettingsView() {
        if isSettingsExpanded {
            isSettingsExpanded = false
            updateExpandedMenuBarWatcherIfNeeded()
            syncWindows()
        } else {
            openSettingsPanel()
        }
    }

    func openSettingsPanel() {
        refreshSeparatorBoundaryCache()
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
        if statusService.isAccessibilityTrusted(promptIfNeeded: false) != isAccessibilityTrusted {
            refreshEntriesAsync()
        }
        if permissionWindow == nil {
            permissionWindow = PermissionOnboardingWindow(controller: self)
        }
        permissionWindow?.presentCenteredOrDocked()
        startOnboardingPermissionPolling()
    }

    private func startOnboardingPermissionPolling() {
        guard permissionPollTask == nil else { return }
        permissionPollTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .milliseconds(800))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                let nextAX = self.statusService.isAccessibilityTrusted(promptIfNeeded: false)
                if nextAX != self.isAccessibilityTrusted {
                    self.refreshEntriesAsync()
                }
            }
        }
    }

    func permissionWindowDidClose(_ window: PermissionOnboardingWindow) {
        guard permissionWindow === window else { return }
        permissionPollTask?.cancel()
        permissionPollTask = nil
        permissionWindow = nil
    }

    // MARK: - FloatBar Tray Engine

    private func nextDiscoveryGeneration() -> UInt64 {
        discoveryGeneration &+= 1
        return discoveryGeneration
    }

    private func currentLivePIDs() -> Set<pid_t> {
        var pids: Set<pid_t> = []
        let apps = NSWorkspace.shared.runningApplications
        pids.reserveCapacity(apps.count)
        for app in apps where !app.isTerminated {
            pids.insert(app.processIdentifier)
        }
        return pids
    }

    private func cancelAllPIDProbeTasks() {
        for entry in pidProbeTasks.values { entry.task.cancel() }
        pidProbeTasks.removeAll()
    }

    private func handleProcessLifecycleDelta(_ delta: ProcessLifecycleDelta) {
        guard !isTerminating, !isSystemAsleep else { return }

        // 1. Instant 0ms removal for terminated PIDs (covers LSUIElement & background helpers too).
        if !delta.terminatedPIDs.isEmpty {
            for pid in delta.terminatedPIDs {
                pidProbeTasks.removeValue(forKey: pid)?.task.cancel()
                incrementalCommitGenerations.removeValue(forKey: pid)
            }
            let removedAnyRightBarEntry = discoveredEntries.contains {
                delta.terminatedPIDs.contains($0.pid) && isEntryVisibleOnNativeRightBar($0)
            }
            let pruned = StatusDiscoveryMerger.removeEntries(in: discoveredEntries, forPIDs: delta.terminatedPIDs)
            if pruned.count != discoveredEntries.count {
                discoveredEntries = pruned
                refreshSeparatorBoundaryCache()
                reconcile()
                if removedAnyRightBarEntry {
                    scheduleRightBarBoundaryFollowUp()
                }
            }
        }

        guard isAccessibilityTrusted else { return }

        // 2. Targeted per-PID probing for newly launched processes (fast native & slow Electron apps).
        for pid in delta.launchedPIDs {
            guard shouldProbeRunningProcess(pid: pid) else { continue }
            scheduleLaunchProbe(for: pid, immediate: false)
        }

        // 3. Regular app didLaunch signal: fire an immediate targeted probe if not discovered yet.
        for pid in delta.readyPIDs {
            guard !discoveredEntries.contains(where: { $0.pid == pid }),
                  shouldProbeRunningProcess(pid: pid)
            else { continue }
            scheduleLaunchProbe(for: pid, immediate: true)
        }
    }

    private func shouldProbeRunningProcess(pid: pid_t) -> Bool {
        guard pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated
        else { return false }
        let name = app.localizedName ?? app.bundleIdentifier ?? app.executableURL?.lastPathComponent ?? ""
        return !StatusDiscoveryFilter.shouldSkipDiscovery(
            bundleIdentifier: app.bundleIdentifier,
            bundlePath: app.bundleURL?.path,
            appName: name
        )
    }

    private func scheduleLaunchProbe(for pid: pid_t, immediate: Bool) {
        pidProbeTasks.removeValue(forKey: pid)?.task.cancel()
        let probeID = UUID()
        let delaysMs: [Int] = immediate
            ? [0, 400, 1_200, 2_500, 5_000, 8_500]
            : [250, 800, 1_800, 3_500, 6_000, 9_500]

        let task = Task(priority: .userInitiated) { [weak self, statusService] in
            defer {
                if self?.pidProbeTasks[pid]?.id == probeID {
                    self?.pidProbeTasks.removeValue(forKey: pid)
                }
            }
            let clock = ContinuousClock()
            let origin = clock.now

            for delayMs in delaysMs {
                if delayMs > 0 {
                    do {
                        try await clock.sleep(until: origin + .milliseconds(delayMs))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled, let self, !self.isTerminating, !self.isSystemAsleep else { return }
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }

                let found = await statusService.discoverEntries(forPIDs: [pid])
                guard !Task.isCancelled, !self.isTerminating, !self.isSystemAsleep else { return }
                guard let stillAlive = NSRunningApplication(processIdentifier: pid), !stillAlive.isTerminated else { return }

                if !found.isEmpty {
                    self.applyIncrementalDiscovery(forPID: pid, entries: found)
                    // Newly mounted macOS 26 status items briefly sit on the visible right bar before
                    // ControlCenter pushes them behind our wide separator (~200ms). Re-check once to
                    // lock in the final right-bar vs island placement and catch companion items.
                    do {
                        try await clock.sleep(for: .milliseconds(400))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled, !self.isTerminating, !self.isSystemAsleep,
                          let liveAfter = NSRunningApplication(processIdentifier: pid), !liveAfter.isTerminated
                    else { return }
                    let settled = await statusService.discoverEntries(forPIDs: [pid])
                    guard !Task.isCancelled, !self.isTerminating else { return }
                    if !settled.isEmpty {
                        self.applyIncrementalDiscovery(forPID: pid, entries: settled)
                    }
                    return
                }
            }
        }
        pidProbeTasks[pid] = (id: probeID, task: task)
    }

    private func applyIncrementalDiscovery(forPID pid: pid_t, entries: [StatusEntry]) {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
        let updated = StatusDiscoveryMerger.replaceEntries(in: discoveredEntries, forPID: pid, with: entries)
        incrementalCommitGenerations[pid] = nextDiscoveryGeneration()
        guard updated != discoveredEntries else { return }
        discoveredEntries = updated
        refreshSeparatorBoundaryCache()
        reconcile()
    }

    private func commitFullDiscovery(_ entries: [StatusEntry], scanStartGeneration: UInt64) {
        let livePIDs = currentLivePIDs()
        let merged = StatusDiscoveryMerger.mergeFullScan(
            scanned: entries,
            current: discoveredEntries,
            livePIDs: livePIDs,
            incrementalGenerations: incrementalCommitGenerations,
            scanStartGeneration: scanStartGeneration
        )
        incrementalCommitGenerations = incrementalCommitGenerations.filter { livePIDs.contains($0.key) }
        discoveredEntries = merged
        refreshSeparatorBoundaryCache()
        reconcile()
    }

    private func scheduleRightBarBoundaryFollowUp() {
        rightBarBoundaryFollowUpTask?.cancel()
        rightBarBoundaryFollowUpTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(280))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, !self.isTerminating, !self.isSystemAsleep else { return }
            self.rightBarBoundaryFollowUpTask = nil
            let prevBoundary = self.cachedSeparatorRightX
            let prevLeftEdge = self.cachedVisibleRightBarLeftEdge
            self.refreshSeparatorBoundaryCache()
            if self.cachedSeparatorRightX != prevBoundary || self.cachedVisibleRightBarLeftEdge != prevLeftEdge {
                self.syncSystemMonitorWindow()
            }
        }
    }

    /// Lightweight Layer-25 window-ID watcher active ONLY while the tray drawer is expanded (0% idle CPU
    /// while collapsed). Catches already-running apps that dynamically toggle their status bar icon on/off
    /// or native Command-drag reordering without restarting any process.
    private func updateExpandedMenuBarWatcherIfNeeded() {
        let shouldWatch = islandState.isExpanded
            && (islandState.activeTab ?? .tray) == .tray
            && !isSettingsExpanded
            && isAccessibilityTrusted
            && !isSystemAsleep
            && !isTerminating
        guard shouldWatch else {
            expandedMenuBarWatchTask?.cancel()
            expandedMenuBarWatchTask = nil
            return
        }
        guard expandedMenuBarWatchTask == nil else { return }
        expandedMenuBarWatchTask = Task(priority: .utility) { [weak self, statusService] in
            let clock = ContinuousClock()
            var lastSignature = await statusService.mountedMenuBarWindowIDs()
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .milliseconds(1_200))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isTerminating, !self.isSystemAsleep else { return }
                let current = await statusService.mountedMenuBarWindowIDs()
                guard !Task.isCancelled else { return }
                if current != lastSignature {
                    lastSignature = current
                    if !self.isMovingTopBarEntry
                        && !self.isTemporarySeparatorRevealed
                        && self.entryActionTask == nil
                        && !self.isRefreshing
                    {
                        self.refreshEntriesAsync()
                    }
                }
            }
        }
    }

    func refreshEntriesAsync() {
        guard !isTerminating else { return }
        let wasTrusted = isAccessibilityTrusted
        isAccessibilityTrusted = statusService.isAccessibilityTrusted(promptIfNeeded: false)
        if isAccessibilityTrusted != wasTrusted {
            syncHUDInterceptor()
            if isAccessibilityTrusted {
                permissionWindow?.dismissWindow()
            }
            updateExpandedMenuBarWatcherIfNeeded()
        }

        let previous = discoveryTask
        previous?.cancel()
        guard isAccessibilityTrusted else {
            isRefreshing = false
            cancelAllPIDProbeTasks()
            discoveredEntries = []
            reconcile()
            return
        }

        isRefreshing = true
        let scanStartGen = nextDiscoveryGeneration()
        discoveryTask = Task(priority: .userInitiated) { [weak self, statusService] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let entries = await statusService.discoverEntries()
            guard !Task.isCancelled, let self else { return }
            self.discoveryTask = nil
            self.isRefreshing = false
            self.commitFullDiscovery(entries, scanStartGeneration: scanStartGen)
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
        runEntryAction(for: entry) { [weak self, weak anchorView] in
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
            if entry.isOccludedByNotch && entry.frame.x < 0 {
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
        temporarySeparatorRestoreTask = nil
        separatorBoundaryRecoveryTask?.cancel()
        separatorBoundaryRecoveryTask = nil
        isTemporarySeparatorRevealed = true
        temporarySeparatorRevealPID = entry.pid
        separatorService.setHidingLeftItems(false)
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else {
            restoreTemporarySeparatorIfNeeded()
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
            while clock.now < deadline {
                do {
                    try await clock.sleep(for: .milliseconds(200))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                let hasPopover = Self.hasOnScreenPopoverWindow(pid: pid)
                if hasPopover {
                    sawWindow = true
                } else if sawWindow || clock.now >= started + .milliseconds(1_200) {
                    break
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.restoreTemporarySeparatorIfNeeded()
        }
    }

    private func restoreTemporarySeparatorIfNeeded() {
        temporarySeparatorRestoreTask?.cancel()
        temporarySeparatorRestoreTask = nil
        temporarySeparatorRevealPID = nil
        guard isTemporarySeparatorRevealed else { return }
        isTemporarySeparatorRevealed = false
        separatorService.setHidingLeftItems(true)
        scheduleSeparatorBoundaryRecovery()
    }

    /// Re-measures the native right bar after macOS ControlCenter finishes expanding the separator
    /// back to `10_000pt` so the System Monitor capsule reappears reliably with accurate space checks.
    private func scheduleSeparatorBoundaryRecovery() {
        separatorBoundaryRecoveryTask?.cancel()
        separatorBoundaryRecoveryTask = Task { [weak self] in
            let clock = ContinuousClock()
            for (index, delayMs) in [220, 330].enumerated() {
                do {
                    try await clock.sleep(for: .milliseconds(delayMs))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isTerminating, !self.isSystemAsleep else { return }
                guard !self.isTemporarySeparatorRevealed else { return }
                self.refreshSeparatorBoundaryCache()
                self.syncSystemMonitorWindow()
                if index == 1 && self.islandState.isExpanded && !self.isRefreshing {
                    self.refreshEntriesAsync()
                }
            }
            self?.separatorBoundaryRecoveryTask = nil
        }
    }

    private static func hasOnScreenPopoverWindow(pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = window[kCGWindowLayer as String] as? Int, (1...102).contains(layer),
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = bounds["Width"], let height = bounds["Height"],
                  (layer != 25 || height > 46),
                  width >= 24, height >= 20,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return false }
            return true
        }
    }

    func forwardRightClick(for entry: StatusEntry) {
        runEntryAction(for: entry) { [statusService] in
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
        updateUnreadNotificationTracker()
        syncWindows()
        refreshBadgesAsync()
    }

    private func runEntryAction(
        for entry: StatusEntry,
        action: @escaping @MainActor () async -> TriggerOutcome?
    ) {
        statusService.restoreTemporaryReveal()
        guard entryActionTask == nil else { return }
        lastTriggeredEntryPID = entry.pid
        lastTriggeredEntryAppBundlePath = entry.appBundlePath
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

    // MARK: - Badge Monitor

    private func startBadgeMonitor() {
        guard badgeMonitorTask == nil, !isSystemAsleep, !isTerminating else { return }
        badgeMonitorTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let interval: Duration = (self?.unreadApps.isEmpty == false) ? .seconds(3) : .seconds(6)
                do {
                    try await clock.sleep(for: interval)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                if self.foregroundBadgeWatchTask == nil {
                    self.refreshBadgesAsync()
                }
            }
        }
    }

    private var hasVisibleFrontmostUnreadBubble: Bool {
        guard !isSystemAsleep, !isTerminating,
              let front = NSWorkspace.shared.frontmostApplication
        else { return false }
        let frontPath = front.bundleURL?.path
        let frontBundleID = front.bundleIdentifier
        return unreadApps.contains { pair in
            let dedupKey = Self.unreadDedupKey(for: pair.entry)
            guard !unreadDismissalTracker.isDismissed(key: dedupKey, currentBadge: pair.badge) else {
                return false
            }
            return pair.entry.matchesApplication(bundlePath: frontPath, bundleIdentifier: frontBundleID)
        }
    }

    /// Runs a lightweight 350ms badge check ONLY while the frontmost app currently has a visible
    /// unread bubble (including helper-hosted apps like Feishu/`Lark Helper`), so clearing a chat
    /// dismisses or decrements the bubble almost immediately with zero background polling overhead.
    private func updateForegroundBadgeWatcherIfNeeded() {
        guard hasVisibleFrontmostUnreadBubble else {
            foregroundBadgeWatchTask?.cancel()
            foregroundBadgeWatchTask = nil
            return
        }
        guard foregroundBadgeWatchTask == nil else { return }
        foregroundBadgeWatchTask = Task(priority: .utility) { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isTerminating, !self.isSystemAsleep else { return }
                guard self.hasVisibleFrontmostUnreadBubble else { break }
                self.refreshBadgesAsync()
            }
            self?.foregroundBadgeWatchTask = nil
        }
    }

    private func refreshBadgesAsync() {
        guard !isSystemAsleep, !isTerminating else { return }
        badgeRefreshTask?.cancel()
        let candidates = visibleEntries.filter {
            !isEntryVisibleOnNativeRightBar($0) && !state.isBadgeMuted($0.id)
        }
        guard !candidates.isEmpty else {
            badgeRefreshTask = nil
            if !entryBadges.isEmpty {
                entryBadges = [:]
                updateUnreadNotificationTracker()
                updateForegroundBadgeWatcherIfNeeded()
                syncWindows()
            }
            return
        }
        badgeRefreshTask = Task(priority: .utility) { [weak self, badgeService] in
            guard !Task.isCancelled else { return }
            let updated = await badgeService.readBadges(for: candidates)
            guard !Task.isCancelled, let self else { return }
            self.badgeRefreshTask = nil
            if updated != self.entryBadges {
                self.entryBadges = updated
                self.updateUnreadNotificationTracker()
                self.syncWindows()
            }
            self.updateForegroundBadgeWatcherIfNeeded()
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

        if let record = taskStore.tasks.first(where: { $0.id == payload.id }) {
            resolveSessionTitleIfSupported(for: record)
            if payload.status != .running, let integration = taskSessionIntegrations[payload.source] {
                checkActiveSessionOnTaskArrival(taskID: payload.id, integration: integration)
            } else {
                updateActiveSessionWatcherIfNeeded()
            }
        } else {
            updateActiveSessionWatcherIfNeeded()
        }
    }

    /// If the user is already looking at the exact conversation when a task completes/fails/needs attention,
    /// turn the newly arrived bubble into a brief 2.5s confirmation flash instead of leaving it pinned forever.
    private func checkActiveSessionOnTaskArrival(taskID: String, integration: any TaskSessionIntegrating) {
        arrivalSessionTasks[taskID]?.cancel()
        pendingArrivalSessionChecks.insert(taskID)
        arrivalSessionTasks[taskID] = Task { [weak self, integration] in
            defer {
                self?.arrivalSessionTasks[taskID] = nil
                self?.pendingArrivalSessionChecks.remove(taskID)
                self?.updateActiveSessionWatcherIfNeeded()
            }
            let activeTaskID = await integration.activeSessionTaskIDIfFrontmost()
            guard !Task.isCancelled, let self else { return }
            if let activeTaskID, activeTaskID.lowercased() == taskID.lowercased() {
                if self.taskStore.setBubbleExpiration(Date().addingTimeInterval(1.4), for: taskID) {
                    self.scheduleTaskBubbleExpirationIfNeeded()
                    self.syncWindows()
                }
            }
        }
    }

    /// Auto-dismisses persistent bubbles once the user switches back into their exact conversation.
    /// Deliberately skips transient 2.5s arrival flashes (`bubbleExpiresAt != nil`) so they finish smoothly.
    private func reconcileActiveSessionTaskBubblesAsync() {
        guard !isSystemAsleep, !isTerminating else { return }
        let now = Date()
        let activeIntegrations = taskSessionIntegrations.values.filter { integration in
            taskStore.hasPersistentActionableBubble(for: integration.source, at: now)
        }
        guard !activeIntegrations.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            var dismissedAny = false
            for integration in activeIntegrations {
                guard !self.isTerminating, !self.isSystemAsleep else { return }
                guard let activeTaskID = await integration.activeSessionTaskIDIfFrontmost() else { continue }
                let targetLower = activeTaskID.lowercased()
                let nowCheck = Date()
                let matches = self.taskStore.tasks.filter {
                    $0.source == integration.source
                        && $0.bubbleExpiresAt == nil
                        && !self.pendingArrivalSessionChecks.contains($0.id)
                        && $0.isActionableForBubble(at: nowCheck)
                        && $0.id.lowercased() == targetLower
                }
                for match in matches {
                    self.taskStore.dismissBubble(for: match.id)
                    dismissedAny = true
                }
            }
            if dismissedAny {
                self.scheduleTaskBubbleExpirationIfNeeded()
                self.updateActiveSessionWatcherIfNeeded()
                self.syncWindows()
            }
        }
    }

    /// Runs a lightweight 350ms active-session check ONLY while both:
    /// (1) an integrated source has a persistent actionable bubble, AND
    /// (2) that source's host app is currently frontmost. Zero overhead otherwise.
    private func updateActiveSessionWatcherIfNeeded() {
        let shouldWatch: Bool = {
            guard !isSystemAsleep, !isTerminating,
                  let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            else { return false }
            let now = Date()
            return taskSessionIntegrations.values.contains { integration in
                integration.source.defaultAppBundleID == frontBundleID
                    && taskStore.hasPersistentActionableBubble(for: integration.source, at: now)
            }
        }()

        guard shouldWatch else {
            activeSessionWatchTask?.cancel()
            activeSessionWatchTask = nil
            return
        }
        guard activeSessionWatchTask == nil else { return }
        activeSessionWatchTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                do {
                    try await clock.sleep(for: .milliseconds(350))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isTerminating, !self.isSystemAsleep else { return }
                self.reconcileActiveSessionTaskBubblesAsync()
                let frontBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                let now = Date()
                let stillRelevant = self.taskSessionIntegrations.values.contains { integration in
                    integration.source.defaultAppBundleID == frontBundleID
                        && self.taskStore.hasPersistentActionableBubble(for: integration.source, at: now)
                }
                if !stillRelevant {
                    break
                }
            }
            self?.activeSessionWatchTask = nil
        }
    }

    private func resolveSessionTitleIfSupported(for record: TaskRecord) {
        guard let integration = taskSessionIntegrations[record.source] else { return }
        let taskID = record.id
        titleResolutionTasks[taskID]?.cancel()
        titleResolutionTasks[taskID] = Task { [weak self, integration] in
            defer { self?.titleResolutionTasks[taskID] = nil }
            guard let resolved = await integration.resolveSessionTitle(for: record),
                  !Task.isCancelled,
                  let self
            else { return }
            if self.taskStore.updateResolvedTitle(for: taskID, title: resolved) {
                self.syncWindows()
            }
        }
    }

    func openTaskOrigin(_ task: TaskRecord) {
        taskStore.dismissBubble(for: task.id)
        scheduleTaskBubbleExpirationIfNeeded()
        updateActiveSessionWatcherIfNeeded()
        syncWindows()

        if let link = task.deepLinkURL, let url = URL(string: link), NSWorkspace.shared.open(url) {
            return
        }
        if let integration = taskSessionIntegrations[task.source] {
            sessionFocusTask?.cancel()
            sessionFocusTask = Task { [weak self, integration] in
                let focused = await integration.focusSession(for: task)
                guard !Task.isCancelled, let self else { return }
                if !focused {
                    self.activateTaskOwningApp(for: task)
                }
            }
            return
        }
        activateTaskOwningApp(for: task)
    }

    private func activateTaskOwningApp(for task: TaskRecord) {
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

    func dismissTaskBubble(id: String) {
        taskStore.dismissBubble(for: id)
        scheduleTaskBubbleExpirationIfNeeded()
        updateActiveSessionWatcherIfNeeded()
        syncWindows()
    }

    func dismissUnreadBubble(dedupKey: String, badge: NotificationBadge) {
        unreadDismissalTracker.dismiss(key: dedupKey, badge: badge)
        updateForegroundBadgeWatcherIfNeeded()
        syncWindows()
    }

    func dismissUnreadBubble(for entry: StatusEntry) {
        guard let badge = entryBadges[entry.id], badge != .none else { return }
        dismissUnreadBubble(dedupKey: Self.unreadDedupKey(for: entry), badge: badge)
    }

    func dismissAllTaskBubbles() {
        taskStore.dismissAllBubbles()
        scheduleTaskBubbleExpirationIfNeeded()
        updateActiveSessionWatcherIfNeeded()
        syncWindows()
    }

    /// Dismisses every currently surfaced notification bubble:
    /// - AI/terminal tasks are marked bubble-dismissed (records stay in the Tasks tab).
    /// - Unread apps are temporarily dismissed at their current badge watermark so any new message
    ///   immediately re-surfaces without permanently muting the app.
    func dismissAllNotificationBubbles() {
        taskStore.dismissAllBubbles()
        for pair in unreadApps {
            unreadDismissalTracker.dismiss(
                key: Self.unreadDedupKey(for: pair.entry),
                badge: pair.badge
            )
        }
        isBubbleStackExpanded = false
        updateOutsideClickMonitor()
        scheduleTaskBubbleExpirationIfNeeded()
        updateActiveSessionWatcherIfNeeded()
        updateForegroundBadgeWatcherIfNeeded()
        syncWindows()
    }

    private func showSingleTaskBubbleMenu(_ task: TaskRecord, anchoredTo anchor: NSView) {
        let actionableCount = taskStore.actionableBubbleTasks(at: Date()).count
        let target = TaskBubbleMenuTarget(controller: self, task: task, totalTaskBubbleCount: actionableCount)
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
        updateActiveSessionWatcherIfNeeded()
        updateTaskReaperIfNeeded()
        updateTaskClockIfNeeded()
        syncWindows()
    }

    func clearFinishedTasks() {
        taskStore.clearFinished()
        scheduleTaskBubbleExpirationIfNeeded()
        updateActiveSessionWatcherIfNeeded()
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
            self.updateActiveSessionWatcherIfNeeded()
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

// MARK: - System Monitor Capsule Context Menu

private final class SystemMonitorContextMenuTarget: NSObject {
    private weak var controller: NotchIslandController?

    init(controller: NotchIslandController) {
        self.controller = controller
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        guard let controller else { return menu }

        let leftFits = controller.systemMonitorSpaceStatus(for: .leftOfNotch).fits
        let leftTitle = leftFits || controller.state.systemMonitorPlacement == .leftOfNotch
            ? "停靠在刘海左侧"
            : "停靠在刘海左侧（空间不足）"
        let left = item(leftTitle, #selector(placeLeft))
        left.state = controller.state.systemMonitorPlacement == .leftOfNotch ? .on : .off
        menu.addItem(left)

        let rightFits = controller.systemMonitorSpaceStatus(for: .rightOfNotch).fits
        let rightTitle = rightFits || controller.state.systemMonitorPlacement == .rightOfNotch
            ? "停靠在刘海右侧"
            : "停靠在刘海右侧（空间不足）"
        let right = item(rightTitle, #selector(placeRight))
        right.state = controller.state.systemMonitorPlacement == .rightOfNotch ? .on : .off
        menu.addItem(right)

        menu.addItem(.separator())

        let metricsSubmenu = NSMenu()
        for metric in SystemMonitorMetric.allCases {
            let mItem = NSMenuItem(title: metric.shortLabel, action: #selector(toggleMetric(_:)), keyEquivalent: "")
            mItem.target = self
            mItem.representedObject = metric.rawValue
            mItem.state = controller.state.enabledSystemMonitorMetrics.contains(metric) ? .on : .off
            metricsSubmenu.addItem(mItem)
        }
        let metricsParent = NSMenuItem(title: "显示指标", action: nil, keyEquivalent: "")
        metricsParent.submenu = metricsSubmenu
        menu.addItem(metricsParent)

        menu.addItem(.separator())
        menu.addItem(item("关闭实时状态胶囊", #selector(disableMonitor)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func placeLeft() { controller?.setSystemMonitorPlacement(.leftOfNotch) }
    @objc private func placeRight() { controller?.setSystemMonitorPlacement(.rightOfNotch) }
    @objc private func disableMonitor() { controller?.setSystemMonitorPlacement(.off) }
    @objc private func toggleMetric(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let metric = SystemMonitorMetric(rawValue: raw)
        else { return }
        controller?.toggleSystemMonitorMetric(metric)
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
    private let task: TaskRecord
    private let totalTaskBubbleCount: Int

    init(controller: NotchIslandController, task: TaskRecord, totalTaskBubbleCount: Int) {
        self.controller = controller
        self.task = task
        self.totalTaskBubbleCount = totalTaskBubbleCount
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("消掉此提醒（\(task.compactBubbleText)）", #selector(dismissCurrent)))
        if totalTaskBubbleCount > 1 {
            menu.addItem(item("消掉全部任务提醒（\(totalTaskBubbleCount)）", #selector(dismissAll)))
        }
        menu.addItem(.separator())
        menu.addItem(item("跳转到 \(task.source.displayName)", #selector(openTask)))
        menu.addItem(item("展开任务列表", #selector(openTasksTab)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func dismissCurrent() { controller?.dismissTaskBubble(id: task.id) }
    @objc private func dismissAll() { controller?.dismissAllTaskBubbles() }
    @objc private func openTask() {
        controller?.collapseBubbleStack()
        controller?.openTaskOrigin(task)
    }
    @objc private func openTasksTab() {
        controller?.dismissAllTaskBubbles()
        controller?.expand(to: .tasks)
    }
}

// MARK: - Mixed Notification Stack & Overflow Menu Delegate

private final class NotificationStackMenuTarget: NSObject {
    private weak var controller: NotchIslandController?
    private var itemsByTag: [Int: BubbleNotificationItem] = [:]

    init(controller: NotchIslandController) {
        self.controller = controller
    }

    func makeMenu(for items: [BubbleNotificationItem], includeDismissAllTasks: Bool) -> NSMenu {
        let menu = NSMenu()
        var taskCount = 0

        for (index, entry) in items.enumerated() {
            itemsByTag[index] = entry
            switch entry {
            case .task(let record):
                taskCount += 1
                let detail = record.title.isEmpty ? record.detail : record.title
                let menuItem = NSMenuItem(
                    title: "\(record.compactBubbleText)  ·  \(detail)",
                    action: #selector(selectItem(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.tag = index
                let symbol: String = switch record.status {
                case .needsAttention: "exclamationmark.circle.fill"
                case .failed: "xmark.circle.fill"
                case .completed: "checkmark.circle.fill"
                case .running: "circle.fill"
                }
                menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                menu.addItem(menuItem)

            case .unread(let app):
                let countLabel = app.badge.displayText.map { $0.isEmpty ? "新消息" : "\($0) 条未读" } ?? "新消息"
                let menuItem = NSMenuItem(
                    title: "\(app.appName)  ·  \(countLabel)",
                    action: #selector(selectItem(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.tag = index
                if let icon = controller?.icon(forEntryID: app.entryID)?.copy() as? NSImage {
                    icon.size = NSSize(width: 16, height: 16)
                    menuItem.image = icon
                }
                menu.addItem(menuItem)
            }
        }

        if includeDismissAllTasks && !items.isEmpty {
            menu.addItem(.separator())
            let dismissAll = NSMenuItem(
                title: items.count > 1 ? "消掉全部通知提醒（\(items.count)）" : "消掉此通知提醒",
                action: #selector(dismissAllNotifications),
                keyEquivalent: ""
            )
            dismissAll.target = self
            menu.addItem(dismissAll)
        }

        menu.addItem(.separator())
        let expandItem = NSMenuItem(title: "展开灵动岛", action: #selector(expandIsland), keyEquivalent: "")
        expandItem.target = self
        menu.addItem(expandItem)
        return menu
    }

    @objc private func selectItem(_ sender: NSMenuItem) {
        guard let item = itemsByTag[sender.tag] else { return }
        controller?.handleNotificationItemClicked(item, anchorView: nil, rightClick: false)
    }

    @objc private func dismissAllNotifications() {
        controller?.dismissAllNotificationBubbles()
    }

    @objc private func expandIsland() {
        controller?.expand(to: .tray)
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

        if items.count == 1, let single = items.first {
            let dismissItem = NSMenuItem(
                title: "消掉此提醒（有新消息自动再显）",
                action: #selector(dismissEntry(_:)),
                keyEquivalent: ""
            )
            dismissItem.target = self
            dismissItem.tag = 0
            menu.addItem(dismissItem)

            let muteItem = NSMenuItem(title: "永久忽略 \(single.entry.appName) 红点", action: #selector(muteEntry(_:)), keyEquivalent: "")
            muteItem.target = self
            muteItem.tag = 0
            menu.addItem(muteItem)
        } else {
            let muteSubmenu = NSMenu()
            for (index, pair) in items.enumerated() {
                let muteItem = NSMenuItem(title: "永久忽略 \(pair.entry.appName) 红点", action: #selector(muteEntry(_:)), keyEquivalent: "")
                muteItem.target = self
                muteItem.tag = index
                muteSubmenu.addItem(muteItem)
            }
            let muteParent = NSMenuItem(title: "永久忽略红点通知", action: nil, keyEquivalent: "")
            muteParent.submenu = muteSubmenu
            menu.addItem(muteParent)
        }

        menu.addItem(.separator())
        let expandItem = NSMenuItem(title: "展开灵动岛", action: #selector(expandIsland), keyEquivalent: "")
        expandItem.target = self
        menu.addItem(expandItem)
        return menu
    }

    @objc private func openEntry(_ sender: NSMenuItem) {
        guard let entry = entriesByTag[sender.tag] else { return }
        controller?.collapseBubbleStack()
        controller?.openOwningApplication(for: entry)
    }

    @objc private func dismissEntry(_ sender: NSMenuItem) {
        guard let entry = entriesByTag[sender.tag] else { return }
        controller?.dismissUnreadBubble(for: entry)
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
