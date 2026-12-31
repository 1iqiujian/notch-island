import AppKit
import NotchIslandDomain

enum MenuBarMoveOutcome: Equatable, Sendable {
    /// Teleported cleanly across the separator or reordered live on macOS 26 with zero flicker.
    case moved
    /// Hard-unmounted by macOS 26 capacity limit (no layer-25 window); updated preferred right-bar position for next relaunch.
    case scheduledPreferredPositionOnRelaunch
    /// Move could not complete.
    case failed
}

enum OffscreenClickResult: Equatable, Sendable {
    /// Zero-teleport off-screen click executed (toggle action, popover anchored in-place, or native menu).
    case completed(TriggerOutcome)
    /// Off-screen click opened the app's static `AXMenu`; dismissed via `AXCancel` so the caller
    /// can pop the fast top-level mirrored menu in-place and remember this button.
    case swappedStaticMenuToInPlace([MirroredMenuNode])
    /// Off-screen click opened a WindowServer-locked popup (e.g. SwiftUI `MenuBarExtra(.window)`)
    /// whose real CG window stayed off-screen (`x < 0`) despite `AXPosition`; closed cleanly so
    /// the caller can fast-reveal this single icon on the right bar and remember this app.
    case lockedOffscreenPopover
}

/// Platform boundary for asynchronous Accessibility discovery, in-place menu mirroring,
/// zero-cursor-move off-screen clicks, and right-bar drag reordering across the Menu Bar Separator.
protocol StatusEntryInteracting {
    func isAccessibilityTrusted(promptIfNeeded: Bool) -> Bool
    func discoverEntries() async -> [StatusEntry]
    func discoverEntries(forPIDs pids: [pid_t]) async -> [StatusEntry]
    func mountedMenuBarWindowIDs() async -> Set<Int64>
    func icon(for entry: StatusEntry) -> NSImage
    func readMirroredMenu(for entry: StatusEntry) async -> [MirroredMenuNode]
    func readMirroredSubmenu(for entry: StatusEntry, path: [Int]) -> [MirroredMenuNode]
    func pressMirroredMenuItem(for entry: StatusEntry, path: [Int]) async -> TriggerOutcome
    func triggerPrimaryAction(for entry: StatusEntry) async -> TriggerOutcome
    func triggerNativeClick(for entry: StatusEntry, rightClick: Bool) async -> TriggerOutcome
    func triggerOffscreenClick(
        for entry: StatusEntry,
        rightClick: Bool,
        popoverAnchor: PopoverAnchorTarget
    ) async -> OffscreenClickResult
    func triggerLockedPopoverReveal(
        for entry: StatusEntry,
        rightClick: Bool,
        separatorFrame: CGRect?,
        rightBarMinX: CGFloat,
        safeZoneMinX: CGFloat,
        onRestored: @escaping @MainActor () -> Void
    ) async -> TriggerOutcome
    func isLockedPopoverPopupActive() -> Bool
    func toggleActiveLockedPopoverClosed() async
    func restoreLockedPopoverReveal()
    func waitForLockedPopoverRestoration() async
    func teleportEntryAcrossSeparator(
        _ entry: StatusEntry,
        toVisibleRightBar: Bool,
        separatorFrame: CGRect?,
        rightBarMinX: CGFloat,
        screenWidth: CGFloat
    ) async -> MenuBarMoveOutcome
    func teleportEntry(_ source: StatusEntry, relativeTo target: StatusEntry, placeRight: Bool) async -> Bool
    func quitOwningApp(for entry: StatusEntry) -> Bool
}

/// Captures real macOS status bar item pixel images on demand (Option B, requires Screen Recording).
protocol StatusItemImageCapturing: AnyObject {
    func isScreenCaptureTrusted() -> Bool
    func captureImages(for entries: [StatusEntry], scale: CGFloat) async -> [StatusEntryID: NSImage]
    func captureImage(for entry: StatusEntry, scale: CGFloat) async -> NSImage?
}

/// Manages the native macOS `NSStatusItem` invisible wide-spacer separator that hides icons
/// to its left behind the notch (0% color mismatch, 0 Screen Recording, 0 purple dot).
protocol MenuBarSeparating: AnyObject {
    var onRequestContextMenu: (@MainActor () -> NSMenu?)? { get set }
    func start(onPositioned: @escaping @MainActor () -> Void)
    /// Current screen-coordinate frame of the separator window (right edge marks the visible/hidden boundary).
    func currentSeparatorFrame() -> CGRect?
    func stop()
}

/// Persists `NotchIslandState` across launches.
protocol StatePersisting {
    func load() -> NotchIslandState
    func save(_ state: NotchIslandState)
}

/// Reads unread application badges from LaunchServices `StatusLabel`.
protocol NotificationBadgeReading {
    func readBadges(for entries: [StatusEntry]) async -> [StatusEntryID: NotificationBadge]
}

/// Intercepts hardware media/brightness keys via `CGEventTap` to suppress native macOS OSDs
/// and drive volume, built-in display brightness, and keyboard backlight cleanly.
protocol SystemHUDIntercepting: AnyObject {
    var onHUDEvent: (@MainActor (HUDEvent) -> Void)? { get set }
    func startIfPossible() -> Bool
    func toggleVolumeMute() -> HUDEvent?
    func stop()
}

/// Manages File Shelf references, ephemeral screenshot/image caching, macOS screenshot auto-capture,
/// thumbnail generation, and native AirDrop sharing.
protocol FileShelfManaging: AnyObject {
    var onAutoCapturedFile: (@MainActor (URL) -> Void)? { get set }
    func setAutoCaptureScreenshots(_ enabled: Bool)
    func cacheEphemeralImage(_ image: NSImage, suggestedName: String) -> URL?
    func thumbnail(for url: URL, size: CGSize) -> NSImage
    func shareViaAirDrop(_ urls: [URL], from view: NSView) -> Bool
    func cleanupEphemeralFiles(except retainedPaths: Set<String>)
    func stop()
}

/// Non-blocking local Unix Domain Socket server receiving NDJSON `TaskEventPayload` lines from `notch-ctl`.
protocol TaskEventServing: AnyObject {
    var onTaskEvent: (@MainActor (TaskEventPayload) -> Void)? { get set }
    var socketPath: String { get }
    var isRunning: Bool { get }
    func start()
    func stop()
}

/// Manages opt-in installation and clean removal of Antigravity & Codex `hooks.json` entries
/// without disturbing unrelated user hooks or configuration files.
protocol TaskHookManaging {
    /// Absolute path to the bundled `notch-ctl` executable used inside generated hook commands.
    var cliExecutablePath: String { get }
    func isHookInstalled(for source: TaskSource) -> Bool
    @discardableResult
    func setHookInstalled(_ installed: Bool, for source: TaskSource) -> Bool
    func terminalUsageSnippet() -> String
}

/// Optional per-source integration for resolving richer host-app session titles and focusing
/// a specific conversation/thread when a task notification is clicked.
/// Removing all implementations leaves Notch Island completely functional via generic app activation.
protocol TaskSessionIntegrating: AnyObject {
    var source: TaskSource { get }
    func resolveSessionTitle(for task: TaskRecord) async -> String?
    func focusSession(for task: TaskRecord) async -> Bool
    /// Returns the task ID (e.g. `"agy:<conversationId>"`) currently open in the host app's active
    /// window when that app is frontmost, or `nil` if inactive or unsupported.
    func activeSessionTaskIDIfFrontmost() async -> String?
}

extension TaskSessionIntegrating {
    func activeSessionTaskIDIfFrontmost() async -> String? { nil }
}

/// Lightweight off-main-thread system telemetry engine (CPU, Apple Silicon thermal sensors,
/// Activity Monitor-aligned RAM, Disk usage, and Network throughput) plus foreground menu bar geometry.
protocol SystemMonitoring: AnyObject {
    var onSnapshot: (@MainActor (SystemMonitorSnapshot) -> Void)? { get set }
    func start(enabledMetrics: Set<SystemMonitorMetric>)
    func updateEnabledMetrics(_ metrics: Set<SystemMonitorMetric>)
    func stop()
    func measureForegroundMenuBarRightEdge(screenMinX: Double, notchMinX: Double) async -> Double?
    func measureVisibleRightBarLeftEdge(notchMaxX: Double, screenMaxX: Double) -> Double?
}
