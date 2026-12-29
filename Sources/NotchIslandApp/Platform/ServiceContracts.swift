import AppKit
import NotchIslandDomain

/// Platform boundary for asynchronous Accessibility discovery, in-place menu mirroring,
/// notch-occluded popover reveal, and native macOS system status item triggers.
protocol StatusEntryInteracting {
    func isAccessibilityTrusted(promptIfNeeded: Bool) -> Bool
    func discoverEntries() async -> [StatusEntry]
    func refreshLiveEntryGeometry(_ entries: [StatusEntry]) async -> [StatusEntry]
    func icon(for entry: StatusEntry) -> NSImage
    func readMirroredMenu(for entry: StatusEntry) async -> [MirroredMenuNode]
    func pressMirroredMenuItem(for entry: StatusEntry, path: [Int]) async -> TriggerOutcome
    func triggerPrimaryAction(for entry: StatusEntry) async -> TriggerOutcome
    func triggerOccludedPopoverWithTempReveal(for entry: StatusEntry) async -> TriggerOutcome
    func triggerRightClickOnVisibleItem(for entry: StatusEntry) async -> TriggerOutcome
    func triggerNativeSystemWidget(_ widget: SystemWidgetKind) async -> Bool
    func restoreTemporaryReveal()
    func waitForTemporaryRevealRestoration() async
    func quitOwningApp(for entry: StatusEntry) -> Bool
}

/// On-demand ScreenCaptureKit capture service for Live Strips (zero purple menu bar pill).
protocol LiveStripCapturing: AnyObject {
    var onStreamStopped: (@MainActor (StatusEntryID) -> Void)? { get set }
    func hasScreenCapturePermission() -> Bool
    func requestScreenCapturePermission()
    func updateActiveStreams(
        entries: [StatusEntry],
        scaleFactor: CGFloat,
        isDarkSurface: Bool,
        fastCadence: Bool,
        onFrame: @escaping @MainActor (StatusEntryID, NSImage) -> Void
    ) async
    func stopAllStreams() async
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

/// Reads live macOS right-bar system metrics (Input Source, Wi-Fi, Battery, Clock).
protocol SystemStatusMonitoring: AnyObject {
    var onUpdate: (@MainActor (SystemStatusSnapshot) -> Void)? { get set }
    func currentSnapshot() -> SystemStatusSnapshot
    func start()
    func stop()
}

/// Intercepts hardware media/brightness keys via `CGEventTap` to suppress native macOS OSDs
/// and drive volume, built-in display brightness, and keyboard backlight cleanly.
protocol SystemHUDIntercepting: AnyObject {
    var onHUDEvent: (@MainActor (HUDEvent) -> Void)? { get set }
    var isRunning: Bool { get }
    func startIfPossible() -> Bool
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

/// Registers the global Overlay Bypass emergency shortcut (Option + Command + B).
protocol GlobalShortcutMonitoring: AnyObject {
    var onToggleOverlayBypass: (@MainActor () -> Void)? { get set }
    func start()
    func stop()
}

/// Captures an opaque, seamless backdrop matching the native macOS menu bar / wallpaper
/// for the Rewritten Status Bar (zero native icon ghosting) and computes adaptive light/dark tone.
struct MenuBarBackdropSnapshot {
    let image: NSImage?
    let fallbackColor: NSColor
    let tone: MenuBarBackdropTone
}

protocol MenuBarBackdropSampling: AnyObject {
    func sampleRightBarBackdrop(for geometry: ActiveDisplayGeometry) async -> MenuBarBackdropSnapshot
}
