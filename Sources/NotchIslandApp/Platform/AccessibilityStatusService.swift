import AppKit
import ApplicationServices
import Carbon
import NotchIslandDomain
import OSLog
import UniformTypeIdentifiers

final class AccessibilityStatusService: StatusEntryInteracting {
    private var icons: [String: NSImage] = [:]
    private lazy var genericIcon = Self.thumbnail(for: NSWorkspace.shared.icon(for: .applicationBundle))
    private var revealInProgress = false
    private var restoreRequested = false
    private var revealWatcher: Task<Void, Never>?

    func isAccessibilityTrusted(promptIfNeeded: Bool) -> Bool {
        let trusted = AXIsProcessTrusted()
        guard promptIfNeeded, !trusted else { return trusted }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func discoverEntries() async -> [StatusEntry] {
        guard AXIsProcessTrusted() else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let applications = NSWorkspace.shared.runningApplications.compactMap { app -> ApplicationSnapshot? in
            guard !app.isTerminated, app.processIdentifier != ownPID else { return nil }
            return ApplicationSnapshot(
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                name: app.localizedName ?? app.bundleIdentifier ?? app.executableURL?.lastPathComponent ?? "未知应用",
                bundlePath: app.bundleURL?.path,
                isInteractive: app.activationPolicy != .prohibited
            )
        }
        let runningKeys = Set(applications.map { Self.iconKey(bundleIdentifier: $0.bundleIdentifier, pid: $0.pid) })
        icons = icons.filter { runningKeys.contains($0.key) }
        return await AccessibilityWorker.discover(applications, displays: DisplayGeometry.current())
    }

    func refreshLiveEntryGeometry(_ entries: [StatusEntry]) async -> [StatusEntry] {
        await AccessibilityWorker.refreshGeometry(entries, displays: DisplayGeometry.current())
    }

    func icon(for entry: StatusEntry) -> NSImage {
        let key = Self.iconKey(bundleIdentifier: entry.bundleIdentifier, pid: entry.pid)
        if let cached = icons[key] { return cached }
        guard let icon = NSRunningApplication(processIdentifier: entry.pid)?.icon else { return genericIcon }
        let image = Self.thumbnail(for: icon)
        icons[key] = image
        return image
    }

    private static func iconKey(bundleIdentifier: String?, pid: pid_t) -> String {
        bundleIdentifier ?? "pid:\(pid)"
    }

    private static func thumbnail(for icon: NSImage) -> NSImage {
        let size = NSSize(width: 38, height: 38)
        let image = NSImage(size: size)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 76, pixelsHigh: 76, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: 76, height: 76), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = size
        image.addRepresentation(bitmap)
        return image
    }

    func readMirroredMenu(for entry: StatusEntry) async -> [MirroredMenuNode] {
        await AccessibilityWorker.readMenu(for: entry)
    }

    func pressMirroredMenuItem(for entry: StatusEntry, path: [Int]) async -> TriggerOutcome {
        await AccessibilityWorker.pressMenuItem(for: entry, path: path)
    }

    func triggerPrimaryAction(for entry: StatusEntry) async -> TriggerOutcome {
        await AccessibilityWorker.pressPrimary(for: entry, acceptPopoverTimeout: true)
    }

    func triggerRightClickOnVisibleItem(for entry: StatusEntry) async -> TriggerOutcome {
        await AccessibilityWorker.rightClick(for: entry, displays: DisplayGeometry.current())
    }

    func triggerNativeSystemWidget(_ widget: SystemWidgetKind) async -> Bool {
        guard !Task.isCancelled else { return false }
        let bundleID = widget == .inputSource ? "com.apple.TextInputMenuAgent" : "com.apple.controlcenter"
        if AXIsProcessTrusted(),
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           await AccessibilityWorker.pressSystemWidget(widget, pid: app.processIdentifier) {
            return true
        }
        guard widget == .inputSource, !Task.isCancelled else { return false }
        return Self.selectNextInputSource()
    }

    private static func selectNextInputSource() -> Bool {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let sources = TISCreateInputSourceList([
                  kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
                  kTISPropertyInputSourceIsSelectCapable as String: true,
              ] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource],
              !sources.isEmpty
        else { return false }
        let index = sources.firstIndex(where: { CFEqual($0, current) })
        guard index == nil || sources.count > 1 else { return false }
        return TISSelectInputSource(sources[((index ?? -1) + 1) % sources.count]) == noErr
    }

    func triggerOccludedPopoverWithTempReveal(for entry: StatusEntry) async -> TriggerOutcome {
        guard !revealInProgress else { return .actionFailed(code: AXError.cannotComplete.rawValue) }
        revealInProgress = true
        restoreRequested = false
        defer { revealInProgress = false }
        revealWatcher?.cancel()
        await revealWatcher?.value
        guard !Task.isCancelled, !restoreRequested else { return .entryNotFound }

        switch await AccessibilityWorker.reveal(entry, displays: DisplayGeometry.current()) {
        case .outcome(let outcome):
            return outcome
        case .activate(let fallback):
            guard !Task.isCancelled, !restoreRequested else { return fallback }
            if NSRunningApplication(processIdentifier: entry.pid)?.activate() == true {
                return .activatedOwningApp
            }
            return fallback
        case .revealed(let reveal):
            let restoreImmediately = restoreRequested || Task.isCancelled
            revealWatcher = Task { [weak self] in
                if !restoreImmediately {
                    await AccessibilityWorker.watchForDismissal(of: reveal)
                }
                await AccessibilityWorker.restore(reveal)
                self?.revealWatcher = nil
            }
            return .temporarilyRevealedAndTriggered
        }
    }

    func restoreTemporaryReveal() {
        if revealInProgress { restoreRequested = true }
        revealWatcher?.cancel()
    }

    func waitForTemporaryRevealRestoration() async {
        await revealWatcher?.value
    }

    func quitOwningApp(for entry: StatusEntry) -> Bool {
        NSRunningApplication(processIdentifier: entry.pid)?.terminate() ?? false
    }
}

private struct ApplicationSnapshot: Sendable {
    let pid: pid_t
    let bundleIdentifier: String?
    let name: String
    let bundlePath: String?
    let isInteractive: Bool
}

private struct DisplayGeometry: Sendable {
    struct Display: Sendable {
        let bounds: CGRect
        let notch: Range<CGFloat>?
    }

    let displays: [Display]

    @MainActor
    static func current() -> Self {
        let displays = NSScreen.screens.compactMap { screen -> Display? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let bounds = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
            let notch: Range<CGFloat>?
            if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
               left.maxX < right.minX {
                notch = left.maxX..<right.minX
            } else {
                notch = nil
            }
            return Display(bounds: bounds, notch: notch)
        }
        return Self(displays: displays)
    }

    nonisolated func display(for frame: EntryRect) -> Display? {
        let origin = CGPoint(x: frame.x, y: frame.y)
        return displays.first(where: { $0.bounds.contains(origin) }) ?? displays.first
    }

    nonisolated func isOccluded(_ frame: EntryRect) -> Bool {
        if frame.x < 0 || frame.y < -5 { return true }
        guard let display = display(for: frame) else { return false }
        if frame.y >= display.bounds.maxY - 20 { return true }
        guard let notch = display.notch else { return false }
        return notch.contains(frame.x) || notch.contains(frame.center.x)
    }
}

private extension EntryRect {
    nonisolated var center: CGPoint {
        CGPoint(x: x + width / 2, y: y + height / 2)
    }
}

private struct TemporaryReveal: Sendable {
    let entry: StatusEntry
    let originalStart: CGPoint
    let movedCenter: CGPoint
    let existingWindows: Set<CGWindowID>
}

private enum RevealResult: Sendable {
    case outcome(TriggerOutcome)
    case activate(fallback: TriggerOutcome)
    case revealed(TemporaryReveal)
}

private nonisolated enum AccessibilityWorker {
    private static let logger = Logger(subsystem: "com.jensen.notchisland", category: "Accessibility")
    private static let systemBundles: Set<String> = [
        "com.apple.controlcenter", "com.apple.systemuiserver", "com.apple.TextInputMenuAgent",
        "com.apple.Spotlight", "com.apple.Siri", "com.apple.notificationcenterui",
    ]

    @concurrent
    static func discover(_ applications: [ApplicationSnapshot], displays: DisplayGeometry) async -> [StatusEntry] {
        guard !Task.isCancelled else { return [] }
        let windowOwners = Set(onScreenWindows().compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        let candidates = applications.filter { app in
            app.isInteractive || windowOwners.contains(app.pid) || isSystemItem(app)
                || app.bundlePath.map { $0.hasSuffix(".app") && !$0.hasPrefix("/System/") } == true
        }
        return await withTaskGroup(of: [StatusEntry].self) { group in
            var remaining = candidates.makeIterator()
            for _ in 0..<4 {
                guard let app = remaining.next() else { break }
                _ = group.addTaskUnlessCancelled { entries(for: app, displays: displays) }
            }
            var result: [StatusEntry] = []
            for await entries in group {
                result.append(contentsOf: entries)
                if let app = remaining.next() {
                    _ = group.addTaskUnlessCancelled { Self.entries(for: app, displays: displays) }
                }
            }
            return result
        }
    }

    private static func entries(for app: ApplicationSnapshot, displays: DisplayGeometry) -> [StatusEntry] {
        guard !Task.isCancelled else { return [] }
        return menuBarChildren(pid: app.pid).enumerated().compactMap { index, item in
            guard !Task.isCancelled, string(kAXRoleAttribute, of: item) == kAXMenuBarItemRole,
                  let frame = frame(of: item), !frame.isEmpty else { return nil }
            let identifier = identifier(of: item)
            return StatusEntry(
                id: StatusEntryID(
                    bundleIdentifier: app.bundleIdentifier, appName: app.name, axIdentifier: identifier, itemIndex: index
                ),
                pid: app.pid,
                bundleIdentifier: app.bundleIdentifier,
                appBundlePath: app.bundlePath,
                appName: app.name,
                itemIndex: index,
                axIdentifier: identifier,
                axTitle: string(kAXTitleAttribute, of: item),
                axDescription: string(kAXDescriptionAttribute, of: item),
                frame: frame,
                isOccludedByNotch: displays.isOccluded(frame),
                isSystemItem: isSystemItem(app),
                // Do not read AXMenu children during discovery: querying kAXChildrenAttribute on an
                // AXMenu triggers target apps' NSMenuDelegate.menuNeedsUpdate(_:), which in apps like
                // Amphetamine can fire a delayed SetFrontProcessWithInfo and hijack Stage Manager focus.
                hasNativeMenu: hasAttachedMenu(of: item)
            )
        }
    }

    private static func isSystemItem(_ app: ApplicationSnapshot) -> Bool {
        app.bundlePath?.hasPrefix("/System/Library/CoreServices/") == true
            || app.bundleIdentifier.map { systemBundles.contains($0) } == true
    }

    @concurrent
    static func refreshGeometry(_ entries: [StatusEntry], displays: DisplayGeometry) async -> [StatusEntry] {
        entries.compactMap { entry in
            guard !Task.isCancelled else { return nil }
            let frame = currentFrame(for: entry)
            let occluded = frame.map { displays.isOccluded($0) } ?? true
            guard occluded != entry.isOccludedByNotch || (frame != nil && frame != entry.frame) else { return nil }
            return StatusEntry(
                id: entry.id, pid: entry.pid, bundleIdentifier: entry.bundleIdentifier, appBundlePath: entry.appBundlePath,
                appName: entry.appName, itemIndex: entry.itemIndex, axIdentifier: entry.axIdentifier,
                axTitle: entry.axTitle, axDescription: entry.axDescription, frame: frame ?? entry.frame,
                isOccludedByNotch: occluded, isSystemItem: entry.isSystemItem, hasNativeMenu: entry.hasNativeMenu,
                badgeText: entry.badgeText
            )
        }
    }

    @concurrent
    static func readMenu(for entry: StatusEntry) async -> [MirroredMenuNode] {
        guard AXIsProcessTrusted(), !Task.isCancelled, let item = matchingItem(for: entry) else { return [] }
        let nodes = menuNodes(of: item, parentPath: [], depth: 0)
        return nodes.contains(where: { !$0.isSeparator }) ? nodes : []
    }

    private static func menuNodes(of parent: AXUIElement, parentPath: [Int], depth: Int) -> [MirroredMenuNode] {
        menuItems(of: parent).enumerated().compactMap { index, item in
            guard !Task.isCancelled, string(kAXRoleAttribute, of: item) == kAXMenuItemRole else { return nil }
            let path = parentPath + [index]
            let title = string(kAXTitleAttribute, of: item)
            let enabled = attribute(kAXEnabledAttribute, of: item) as? Bool ?? true
            let isSeparator = title.isEmpty && (
                string(kAXSubroleAttribute, of: item) == "AXMenuItemSeparator"
                    || (!enabled && children(of: item).isEmpty)
            )
            let children = depth < 3 && !isSeparator
                ? menuNodes(of: item, parentPath: path, depth: depth + 1)
                : []
            guard isSeparator || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !children.isEmpty
            else { return nil }
            return MirroredMenuNode(
                path: path,
                title: title,
                isSeparator: isSeparator,
                isEnabled: enabled,
                markChar: string("AXMenuItemMarkChar", of: item),
                children: children
            )
        }
    }

    @concurrent
    static func pressMenuItem(for entry: StatusEntry, path: [Int]) async -> TriggerOutcome {
        guard AXIsProcessTrusted() else { return .accessibilityDenied }
        guard !Task.isCancelled, !path.isEmpty, path.count <= 4, var item = matchingItem(for: entry)
        else { return .entryNotFound }
        for index in path {
            let items = menuItems(of: item)
            guard items.indices.contains(index), string(kAXRoleAttribute, of: items[index]) == kAXMenuItemRole
            else { return .entryNotFound }
            item = items[index]
        }
        guard !Task.isCancelled else { return .entryNotFound }
        let title = string(kAXTitleAttribute, of: item)
        let result = press(item)
        return result == .success ? .mirroredMenuItemPressed(title: title) : .actionFailed(code: result.rawValue)
    }

    @concurrent
    static func pressPrimary(for entry: StatusEntry, acceptPopoverTimeout: Bool) async -> TriggerOutcome {
        primaryAction(for: entry, acceptPopoverTimeout: acceptPopoverTimeout)
    }

    private static func primaryAction(for entry: StatusEntry, acceptPopoverTimeout: Bool) -> TriggerOutcome {
        guard AXIsProcessTrusted() else { return .accessibilityDenied }
        guard !Task.isCancelled, let item = matchingItem(for: entry), !Task.isCancelled else { return .entryNotFound }
        let before = acceptPopoverTimeout ? popoverWindows(pid: entry.pid) : []
        var result = press(item)
        if result == .invalidUIElement, !Task.isCancelled {
            guard let replacement = matchingItem(for: entry), !Task.isCancelled else { return .entryNotFound }
            result = press(replacement)
        }
        if result == .cannotComplete && acceptPopoverTimeout {
            let openedPopover = !popoverWindows(pid: entry.pid).isSubset(of: before)
            logger.debug("AXPress timed out for PID \(entry.pid). New on-screen window: \(openedPopover).")
            if openedPopover { return .triggered }
        }
        return result == .success ? .triggered : .actionFailed(code: result.rawValue)
    }

    @concurrent
    static func pressSystemWidget(_ widget: SystemWidgetKind, pid: pid_t) async -> Bool {
        guard !Task.isCancelled else { return false }
        let items = menuBarChildren(pid: pid).filter { string(kAXRoleAttribute, of: $0) == kAXMenuBarItemRole }
        func descriptionMatches(_ item: AXUIElement, _ terms: [String]) -> Bool {
            let description = string(kAXDescriptionAttribute, of: item)
            return terms.contains { description.localizedCaseInsensitiveContains($0) }
        }
        func visible(_ item: AXUIElement) -> Bool {
            frame(of: item).map { !$0.isEmpty } ?? false
        }
        func controlCenter() -> AXUIElement? {
            items.first { identifier(of: $0) == "com.apple.menuextra.controlcenter" }
                ?? items.first { descriptionMatches($0, ["控制中心", "Control Center"]) }
        }

        let item: AXUIElement?
        switch widget {
        case .clock:
            item = items.first { identifier(of: $0) == "com.apple.menuextra.clock" }
                ?? items.first { descriptionMatches($0, ["时钟", "Clock"]) && visible($0) }
        case .controlCenter:
            item = controlCenter()
        case .inputSource:
            item = items.first(where: visible)
        case .wifi, .battery:
            let terms = widget == .wifi ? ["wifi", "Wi-Fi"] : ["battery", "电池"]
            let visibleItem = items.first { item in
                let id = identifier(of: item)
                let matches = terms.contains { id.localizedCaseInsensitiveContains($0) }
                    || descriptionMatches(item, terms)
                return matches && (frame(of: item)?.width ?? 0) > 0
            }
            item = visibleItem ?? controlCenter()
        }

        guard let item, !Task.isCancelled else { return false }
        let before = popoverWindows(pid: pid)
        let result = press(item)
        if result == .cannotComplete {
            return !popoverWindows(pid: pid).isSubset(of: before)
        }
        return result == .success
    }

    @concurrent
    static func rightClick(for entry: StatusEntry, displays: DisplayGeometry) async -> TriggerOutcome {
        guard AXIsProcessTrusted() else { return .accessibilityDenied }
        guard !Task.isCancelled, !entry.isOccludedByNotch,
              let current = currentFrame(for: entry), !displays.isOccluded(current)
        else { return .entryNotFound }
        guard !Task.isCancelled, let cursor = CGEvent(source: nil)?.location, click(at: current.center, button: .right)
        else { return .actionFailed(code: AXError.failure.rawValue) }
        try? await Task.sleep(for: .milliseconds(40))
        moveCursor(to: cursor)
        return .triggered
    }

    @concurrent
    static func reveal(_ entry: StatusEntry, displays: DisplayGeometry) async -> RevealResult {
        guard AXIsProcessTrusted() else { return .outcome(.accessibilityDenied) }
        guard !Task.isCancelled else { return .outcome(.entryNotFound) }
        guard let current = currentFrame(for: entry) else { return fallbackAfterPress(entry) }
        guard displays.isOccluded(current) else {
            return .outcome(primaryAction(for: entry, acceptPopoverTimeout: true))
        }
        guard current.y >= -2, current.y < 60, current.x >= 0,
              let display = displays.display(for: current), let notch = display.notch,
              let cursor = CGEvent(source: nil)?.location
        else { return fallbackAfterPress(entry) }
        let targetX = display.bounds.maxX - 241
        guard targetX >= notch.upperBound + max(36, current.width / 2),
              !Task.isCancelled,
              drag(from: current.center, to: CGPoint(x: targetX, y: 14))
        else { return fallbackAfterPress(entry) }

        // Inspect the final location even if closing the panel cancelled the click.
        await settleDrag()
        guard let moved = currentFrame(for: entry) else {
            moveCursor(to: cursor)
            logger.error("Could not locate PID \(entry.pid) after the reveal drag.")
            return fallbackAfterPress(entry)
        }
        let reveal = TemporaryReveal(
            entry: entry, originalStart: current.center, movedCenter: moved.center,
            existingWindows: popoverWindows(pid: entry.pid)
        )
        let didMove = abs(moved.center.x - current.center.x) > 2 || abs(moved.center.y - current.center.y) > 2
        guard didMove, !displays.isOccluded(moved), !Task.isCancelled, click(at: moved.center, button: .left) else {
            if didMove && moved.y >= -2 && moved.y < 60 {
                await restore(reveal)
            }
            moveCursor(to: cursor)
            return fallbackAfterPress(entry)
        }
        try? await Task.sleep(for: .milliseconds(40))
        moveCursor(to: cursor)
        return .revealed(reveal)
    }

    private static func fallbackAfterPress(_ entry: StatusEntry) -> RevealResult {
        guard !Task.isCancelled else { return .outcome(.entryNotFound) }
        // For an off-screen item, AXPress may succeed even when the popover is never shown.
        let before = popoverWindows(pid: entry.pid)
        let outcome = primaryAction(for: entry, acceptPopoverTimeout: false)
        if !popoverWindows(pid: entry.pid).isSubset(of: before) { return .outcome(.triggered) }
        logger.debug("Temporary reveal unavailable for PID \(entry.pid). Falling back to app activation.")
        return .activate(fallback: outcome == .triggered ? .actionFailed(code: AXError.cannotComplete.rawValue) : outcome)
    }

    @concurrent
    static func watchForDismissal(of reveal: TemporaryReveal) async {
        let clock = ContinuousClock()
        let started = clock.now
        let deadline = started + .seconds(15)
        var sawPopover = false
        while !Task.isCancelled, clock.now < deadline {
            do {
                try await clock.sleep(until: min(clock.now + .milliseconds(300), deadline))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let hasPopover = !popoverWindows(pid: reveal.entry.pid).isSubset(of: reveal.existingWindows)
            if hasPopover {
                sawPopover = true
            } else if sawPopover || clock.now >= started + .seconds(1) {
                return
            }
        }
    }

    @concurrent
    static func restore(_ reveal: TemporaryReveal) async {
        guard let current = currentFrame(for: reveal.entry), current.y >= -2, current.y < 60,
              abs(current.center.x - reveal.movedCenter.x) <= max(8, current.width / 2),
              let cursor = CGEvent(source: nil)?.location
        else { return }
        guard drag(from: current.center, to: reveal.originalStart) else { return }
        await settleDrag()
        moveCursor(to: cursor)
        if let restored = currentFrame(for: reveal.entry),
           abs(restored.center.x - reveal.originalStart.x) > max(8, restored.width / 2) {
            logger.warning("The system did not return PID \(reveal.entry.pid) to its original status bar slot.")
        }
    }

    private static func currentFrame(for entry: StatusEntry) -> EntryRect? {
        guard let item = matchingItem(for: entry), let frame = frame(of: item), !frame.isEmpty else { return nil }
        return frame
    }

    private static func popoverWindows(pid: pid_t) -> Set<CGWindowID> {
        Set(onScreenWindows().compactMap { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = window[kCGWindowLayer as String] as? Int, (0...102).contains(layer), layer != 25,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) >= 24, (bounds["Height"] ?? 0) >= 20,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    private static func onScreenWindows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    private static func click(at point: CGPoint, button: CGMouseButton) -> Bool {
        let downType: CGEventType = button == .right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = button == .right ? .rightMouseUp : .leftMouseUp
        guard let down = mouseEvent(downType, at: point, button: button),
              let up = mouseEvent(upType, at: point, button: button) else { return false }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func drag(from start: CGPoint, to end: CGPoint) -> Bool {
        let drags = (1...4).compactMap { step in
            let fraction = CGFloat(step) / 4
            let point = CGPoint(x: start.x + (end.x - start.x) * fraction, y: start.y + (end.y - start.y) * fraction)
            return mouseEvent(.leftMouseDragged, at: point, flags: .maskCommand)
        }
        guard let down = mouseEvent(.leftMouseDown, at: start, flags: .maskCommand),
              let up = mouseEvent(.leftMouseUp, at: end, flags: .maskCommand),
              drags.count == 4 else { return false }
        down.post(tap: .cghidEventTap)
        for event in drags {
            Thread.sleep(forTimeInterval: 0.015)
            event.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.015)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func settleDrag() async {
        // A posted drag still needs to settle when its caller is cancelled.
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(120)) { continuation.resume() }
        }
    }

    private static func moveCursor(to point: CGPoint) {
        mouseEvent(.mouseMoved, at: point)?.post(tap: .cghidEventTap)
    }

    private static func mouseEvent(
        _ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, flags: CGEventFlags = []
    ) -> CGEvent? {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.flags = flags
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        return event
    }

    private static func press(_ item: AXUIElement) -> AXError {
        AXUIElementSetMessagingTimeout(item, 0.4)
        return AXUIElementPerformAction(item, kAXPressAction as CFString)
    }

    private static func matchingItem(for entry: StatusEntry) -> AXUIElement? {
        let items = menuBarChildren(pid: entry.pid)
        if !entry.axIdentifier.isEmpty {
            return items.first {
                identifier(of: $0) == entry.axIdentifier && string(kAXRoleAttribute, of: $0) == kAXMenuBarItemRole
            }
        }
        guard items.indices.contains(entry.itemIndex) else { return nil }
        let item = items[entry.itemIndex]
        return string(kAXRoleAttribute, of: item) == kAXMenuBarItemRole ? item : nil
    }

    private static func menuBarChildren(pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        guard let value = attribute(kAXExtrasMenuBarAttribute, of: app),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return [] }
        return children(of: unsafeDowncast(value, to: AXUIElement.self))
    }

    private static func hasAttachedMenu(of item: AXUIElement) -> Bool {
        guard let menu = children(of: item).first else { return false }
        return string(kAXRoleAttribute, of: menu) == kAXMenuRole
    }

    private static func menuItems(of item: AXUIElement) -> [AXUIElement] {
        guard let menu = children(of: item).first, string(kAXRoleAttribute, of: menu) == kAXMenuRole else { return [] }
        let items = children(of: menu)
        if items.count == 1, let first = items.first {
            let title = string(kAXTitleAttribute, of: first).trimmingCharacters(in: .whitespacesAndNewlines)
            if ["正在载入…", "正在载入...", "Loading...", "Loading…"].contains(title) { return [] }
        }
        return items
    }

    private static func children(of item: AXUIElement) -> [AXUIElement] {
        attribute(kAXChildrenAttribute, of: item) as? [AXUIElement] ?? []
    }

    private static func frame(of item: AXUIElement) -> EntryRect? {
        guard let position = axValue(kAXPositionAttribute, of: item, type: .cgPoint),
              let size = axValue(kAXSizeAttribute, of: item, type: .cgSize)
        else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &point), AXValueGetValue(size, .cgSize, &dimensions),
              point.x.isFinite, point.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite
        else { return nil }
        return EntryRect(x: point.x, y: point.y, width: dimensions.width, height: dimensions.height)
    }

    private static func axValue(_ name: String, of item: AXUIElement, type: AXValueType) -> AXValue? {
        guard let value = attribute(name, of: item), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        return AXValueGetType(axValue) == type ? axValue : nil
    }

    private static func identifier(of item: AXUIElement) -> String {
        string(kAXIdentifierAttribute, of: item).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func string(_ name: String, of item: AXUIElement) -> String {
        attribute(name, of: item) as? String ?? ""
    }

    private static func attribute(_ name: String, of item: AXUIElement) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(item, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success else { return nil }
        return value
    }
}
