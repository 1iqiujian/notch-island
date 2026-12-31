import AppKit
import ApplicationServices
import NotchIslandDomain
import OSLog
import UniformTypeIdentifiers

final class AccessibilityStatusService: StatusEntryInteracting {
    private var icons: [String: NSImage] = [:]
    private lazy var genericIcon = Self.thumbnail(for: NSWorkspace.shared.icon(for: .applicationBundle))
    private var lockedRevealInProgress = false
    private var lockedRestoreRequested = false
    private var lockedRevealWatcher: Task<Void, Never>?
    private var activeLockedReveal: LockedPopoverRevealSession?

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
            snapshot(for: app, ownPID: ownPID)
        }
        let runningKeys = Set(applications.map { Self.iconKey(bundleIdentifier: $0.bundleIdentifier, pid: $0.pid) })
        icons = icons.filter { runningKeys.contains($0.key) }
        return await AccessibilityWorker.discover(applications, displays: DisplayGeometry.current())
    }

    func discoverEntries(forPIDs pids: [pid_t]) async -> [StatusEntry] {
        guard AXIsProcessTrusted(), !pids.isEmpty else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let snapshots = pids.compactMap { pid -> ApplicationSnapshot? in
            guard pid != ownPID, let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return snapshot(for: app, ownPID: ownPID)
        }
        guard !snapshots.isEmpty else { return [] }
        return await AccessibilityWorker.discoverTargeted(snapshots, displays: DisplayGeometry.current())
    }

    func mountedMenuBarWindowIDs() async -> Set<Int64> {
        await AccessibilityWorker.mountedMenuBarWindowIDs()
    }

    private func snapshot(for app: NSRunningApplication, ownPID: pid_t) -> ApplicationSnapshot? {
        guard !app.isTerminated, app.processIdentifier != ownPID else { return nil }
        let name = app.localizedName ?? app.bundleIdentifier ?? app.executableURL?.lastPathComponent ?? "未知应用"
        let bundleID = app.bundleIdentifier
        let bundlePath = app.bundleURL?.path
        guard !StatusDiscoveryFilter.shouldSkipDiscovery(
            bundleIdentifier: bundleID,
            bundlePath: bundlePath,
            appName: name
        ) else { return nil }
        return ApplicationSnapshot(
            pid: app.processIdentifier,
            bundleIdentifier: bundleID,
            name: name,
            bundlePath: bundlePath,
            isInteractive: app.activationPolicy != .prohibited
        )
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
        let size = NSSize(width: 24, height: 24)
        let pixels = 48
        let image = NSImage(size: size)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = size
        image.addRepresentation(bitmap)
        return image
    }

    func readMirroredMenu(for entry: StatusEntry) async -> [MirroredMenuNode] {
        await AccessibilityWorker.readMenu(for: entry)
    }

    func readMirroredSubmenu(for entry: StatusEntry, path: [Int]) -> [MirroredMenuNode] {
        AccessibilityWorker.readSubmenuSync(for: entry, path: path)
    }

    func pressMirroredMenuItem(for entry: StatusEntry, path: [Int]) async -> TriggerOutcome {
        await AccessibilityWorker.pressMenuItem(for: entry, path: path)
    }

    func triggerPrimaryAction(for entry: StatusEntry) async -> TriggerOutcome {
        await AccessibilityWorker.pressPrimary(for: entry, acceptPopoverTimeout: true)
    }

    func triggerNativeClick(for entry: StatusEntry, rightClick: Bool) async -> TriggerOutcome {
        await AccessibilityWorker.nativeClick(
            for: entry,
            button: rightClick ? .right : .left,
            displays: DisplayGeometry.current()
        )
    }

    func triggerOffscreenClick(
        for entry: StatusEntry,
        rightClick: Bool,
        popoverAnchor: PopoverAnchorTarget
    ) async -> OffscreenClickResult {
        guard !Task.isCancelled else { return .completed(.entryNotFound) }
        let related = relatedPIDs(for: entry)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return await AccessibilityWorker.offscreenClickDirect(
            entry,
            rightClick: rightClick,
            relatedPIDs: related,
            ownPID: ownPID,
            popoverAnchor: popoverAnchor
        )
    }

    func triggerLockedPopoverReveal(
        for entry: StatusEntry,
        rightClick: Bool,
        separatorFrame: CGRect?,
        rightBarMinX: CGFloat,
        safeZoneMinX: CGFloat,
        onRestored: @escaping @MainActor () -> Void
    ) async -> TriggerOutcome {
        guard !lockedRevealInProgress else { return .actionFailed(code: AXError.cannotComplete.rawValue) }
        lockedRevealInProgress = true
        lockedRestoreRequested = false
        defer { lockedRevealInProgress = false }

        lockedRevealWatcher?.cancel()
        await lockedRevealWatcher?.value
        guard !Task.isCancelled, !lockedRestoreRequested else { return .entryNotFound }

        let related = relatedPIDs(for: entry)
        let result = await AccessibilityWorker.fastRevealLockedPopoverAndClick(
            entry,
            rightClick: rightClick,
            relatedPIDs: related,
            separatorFrame: separatorFrame,
            rightBarMinX: rightBarMinX,
            safeZoneMinX: safeZoneMinX,
            displays: DisplayGeometry.current()
        )
        switch result {
        case .failed(let outcome):
            return outcome
        case .revealed(let session):
            activeLockedReveal = session
            let restoreImmediately = lockedRestoreRequested || Task.isCancelled
            lockedRevealWatcher = Task { [weak self] in
                if !restoreImmediately {
                    await AccessibilityWorker.watchForLockedPopoverDismissal(of: session)
                }
                await AccessibilityWorker.restoreLockedPopoverBehindSeparator(session)
                self?.activeLockedReveal = nil
                self?.lockedRevealWatcher = nil
                onRestored()
            }
            return .temporarilyRevealedAndTriggered
        }
    }

    func isLockedPopoverPopupActive() -> Bool {
        guard let session = activeLockedReveal else { return false }
        return AccessibilityWorker.hasActiveLockedPopup(for: session)
    }

    func toggleActiveLockedPopoverClosed() async {
        guard let session = activeLockedReveal else { return }
        await AccessibilityWorker.clickLockedRevealIconZeroCursor(session)
        lockedRevealWatcher?.cancel()
    }

    func restoreLockedPopoverReveal() {
        if lockedRevealInProgress { lockedRestoreRequested = true }
        lockedRevealWatcher?.cancel()
    }

    func waitForLockedPopoverRestoration() async {
        await lockedRevealWatcher?.value
    }

    func teleportEntryAcrossSeparator(
        _ entry: StatusEntry,
        toVisibleRightBar: Bool,
        separatorFrame: CGRect?,
        rightBarMinX: CGFloat,
        screenWidth: CGFloat
    ) async -> MenuBarMoveOutcome {
        await AccessibilityWorker.teleportEntryAcrossSeparator(
            entry,
            toVisibleRightBar: toVisibleRightBar,
            separatorFrame: separatorFrame,
            rightBarMinX: rightBarMinX,
            screenWidth: screenWidth
        )
    }

    func teleportEntry(_ source: StatusEntry, relativeTo target: StatusEntry, placeRight: Bool) async -> Bool {
        await AccessibilityWorker.teleportEntry(source, relativeTo: target, placeRight: placeRight)
    }

    private func relatedPIDs(for entry: StatusEntry) -> Set<pid_t> {
        var pids: Set<pid_t> = [entry.pid]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if entry.matchesApplication(bundlePath: app.bundleURL?.path, bundleIdentifier: app.bundleIdentifier) {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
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

private enum MovePlacement: Sendable {
    case leftOfTarget
    case rightOfTarget
}

private struct LockedPopoverRevealSession: Sendable {
    let entry: StatusEntry
    let sourceWindowID: CGWindowID
    let ownerCCPID: pid_t
    let relatedPIDs: Set<pid_t>
    let separatorFrame: CGRect?
    let existingPopupWindows: Set<CGWindowID>
}

private enum LockedPopoverRevealResult: Sendable {
    case revealed(LockedPopoverRevealSession)
    case failed(TriggerOutcome)
}

private nonisolated enum AccessibilityWorker {
    private static let logger = Logger(subsystem: "com.jensen.notchisland", category: "Accessibility")

    @concurrent
    static func discover(_ applications: [ApplicationSnapshot], displays: DisplayGeometry) async -> [StatusEntry] {
        guard !Task.isCancelled else { return [] }
        let windowOwners = Set(onScreenWindows().compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        let candidates = applications.filter { app in
            app.isInteractive || windowOwners.contains(app.pid)
                || app.bundlePath.map { $0.hasSuffix(".app") && !$0.hasPrefix("/System/") } == true
        }
        return await scan(candidates, displays: displays, maxConcurrency: 8)
    }

    @concurrent
    static func discoverTargeted(_ applications: [ApplicationSnapshot], displays: DisplayGeometry) async -> [StatusEntry] {
        guard !Task.isCancelled, !applications.isEmpty else { return [] }
        return await scan(applications, displays: displays, maxConcurrency: min(4, applications.count))
    }

    @concurrent
    static func mountedMenuBarWindowIDs() async -> Set<Int64> {
        guard !Task.isCancelled else { return [] }
        return Set(
            menuBarWindowRecords()
                .filter { $0.rect.width < 1000 }
                .map(\.wid)
        )
    }

    private static func scan(
        _ candidates: [ApplicationSnapshot],
        displays: DisplayGeometry,
        maxConcurrency: Int
    ) async -> [StatusEntry] {
        guard !Task.isCancelled, !candidates.isEmpty else { return [] }
        return await withTaskGroup(of: [StatusEntry].self) { group in
            var remaining = candidates.makeIterator()
            for _ in 0..<max(1, maxConcurrency) {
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
        StatusDiscoveryFilter.isSystemItem(bundleIdentifier: app.bundleIdentifier, bundlePath: app.bundlePath)
    }

    /// Reads ONLY the top-level menu items (`~4-16ms`, never triggering expensive dynamic submenus
    /// such as Amphetamine's "While App is Running" `menuNeedsUpdate:` which stalls for ~1.7s).
    /// Submenus are populated lazily on hover via `readSubmenuSync(for:path:)`.
    @concurrent
    static func readMenu(for entry: StatusEntry) async -> [MirroredMenuNode] {
        guard AXIsProcessTrusted(), !Task.isCancelled else { return [] }
        return readTopLevelMenuSync(for: entry)
    }

    private static func readTopLevelMenuSync(for entry: StatusEntry) -> [MirroredMenuNode] {
        guard AXIsProcessTrusted(), let item = matchingItem(for: entry) else { return [] }
        let nodes = shallowMenuNodes(of: item, parentPath: [])
        return nodes.contains(where: { !$0.isSeparator }) ? nodes : []
    }

    static func readSubmenuSync(for entry: StatusEntry, path: [Int]) -> [MirroredMenuNode] {
        guard AXIsProcessTrusted(), !path.isEmpty, path.count <= 3, var current = matchingItem(for: entry) else {
            return []
        }
        for index in path {
            let items = menuItems(of: current)
            guard items.indices.contains(index), string(kAXRoleAttribute, of: items[index]) == kAXMenuItemRole else {
                return []
            }
            current = items[index]
        }
        let nodes = shallowMenuNodes(of: current, parentPath: path)
        return nodes.contains(where: { !$0.isSeparator }) ? nodes : []
    }

    private static func shallowMenuNodes(of parent: AXUIElement, parentPath: [Int]) -> [MirroredMenuNode] {
        menuItems(of: parent).enumerated().compactMap { index, item in
            guard !Task.isCancelled, string(kAXRoleAttribute, of: item) == kAXMenuItemRole else { return nil }
            let path = parentPath + [index]
            let title = string(kAXTitleAttribute, of: item)
            let enabled = attribute(kAXEnabledAttribute, of: item) as? Bool ?? true
            let hasSubmenu = hasAttachedMenu(of: item)
            let isSeparator = title.isEmpty && !hasSubmenu && (
                string(kAXSubroleAttribute, of: item) == "AXMenuItemSeparator"
                    || (!enabled && children(of: item).isEmpty)
            )
            guard isSeparator || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasSubmenu
            else { return nil }
            return MirroredMenuNode(
                path: path,
                title: title,
                isSeparator: isSeparator,
                isEnabled: enabled,
                markChar: string("AXMenuItemMarkChar", of: item),
                hasSubmenu: hasSubmenu && !isSeparator && parentPath.count < 3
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

    @discardableResult
    private static func findAndAnchorOpenedPopover(
        for entry: StatusEntry,
        relatedPIDs: Set<pid_t>,
        beforeAXKeys: Set<String>,
        anchor: PopoverAnchorTarget
    ) -> AXUIElement? {
        // 1. Standard NSPopover / SwiftUI MenuBarExtra(.window): appears as an AXPopover child of AXMenuBarItem.
        if let item = matchingItem(for: entry) {
            for child in children(of: item) where string(kAXRoleAttribute, of: child) == "AXPopover" {
                if anchorAXElement(child, to: anchor) {
                    return child
                }
            }
        }

        // 2. Custom floating NSPanel / SwiftUI MenuBarExtra(.window) / Electron / Tauri tray window
        //    (e.g. WonderBox opens `AXWindow/AXSystemDialog` at layer 101 off-screen at x ≈ -3801).
        for pid in relatedPIDs {
            let appEl = AXUIElementCreateApplication(pid)
            guard let windows = attribute(kAXWindowsAttribute, of: appEl) as? [AXUIElement] else { continue }
            for win in windows {
                guard let rect = frame(of: win), !rect.isEmpty else { continue }
                // Avoid moving large main application windows (e.g. WeChat/Feishu/WonderBox full window).
                guard rect.width >= 80, rect.width < 680, rect.height >= 60, rect.height < 760 else { continue }
                let key = axWindowIdentity(win, pid: pid)
                let isNewWindow = !beforeAXKeys.contains(key)
                let isStrandedOffscreen = rect.x < 0
                guard isNewWindow || isStrandedOffscreen else { continue }
                if anchorAXElement(win, to: anchor) {
                    return win
                }
            }
        }
        return nil
    }

    private static func anchorAXElement(_ element: AXUIElement, to anchor: PopoverAnchorTarget) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue,
              let rect = frame(of: element),
              !rect.isEmpty
        else { return false }

        let target = anchor.targetOrigin(forPopoverWidth: rect.width, height: rect.height)
        var point = CGPoint(x: target.x, y: target.y)
        guard let axPos = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, axPos) == .success
    }

    private static func axWindowIdentities(for relatedPIDs: Set<pid_t>) -> Set<String> {
        var keys: Set<String> = []
        for pid in relatedPIDs {
            let appEl = AXUIElementCreateApplication(pid)
            guard let windows = attribute(kAXWindowsAttribute, of: appEl) as? [AXUIElement] else { continue }
            for win in windows {
                keys.insert(axWindowIdentity(win, pid: pid))
            }
        }
        return keys
    }

    private static func axWindowIdentity(_ window: AXUIElement, pid: pid_t) -> String {
        let title = string(kAXTitleAttribute, of: window)
        let subrole = string(kAXSubroleAttribute, of: window)
        let size = frame(of: window).map { "\(Int($0.width))x\(Int($0.height))" } ?? "0x0"
        return "\(pid)|\(subrole)|\(title)|\(size)"
    }

    /// Zero-teleport off-screen click verified on macOS 26.5.2:
    /// posts `leftMouseDown` + `leftMouseUp` (`flags = .maskControl` for right-click) with windowID
    /// `0x33` directly to ControlCenter's Mach port — strictly 0.0px hardware cursor movement,
    /// zero `.cgSessionEventTap` calls, zero pre-click AX blocking, and zero top-bar shuffling.
    /// - Popovers & `MenuBarExtra(.window)` panels (e.g. WonderBox at layer 101, Cockpit Tools):
    ///   checked FIRST so layer-101 popovers are never mistaken for menus, and snapped beneath Notch Island.
    /// - Static `AXMenu` apps (e.g. Amphetamine left-click): dismissed cleanly via `AXCancel` on the
    ///   `AXMenu` element (0 keyboard/mouse events), then top-level menu read in ~4ms and swapped in-place.
    /// - Toggle/action apps (e.g. Amphetamine right-click via macOS secondary `Control+Click`):
    ///   dispatched at t = 0ms with zero pre-read stall.
    @concurrent
    static func offscreenClickDirect(
        _ entry: StatusEntry,
        rightClick: Bool,
        relatedPIDs: Set<pid_t>,
        ownPID: pid_t,
        popoverAnchor: PopoverAnchorTarget
    ) async -> OffscreenClickResult {
        guard AXIsProcessTrusted() else { return .completed(.accessibilityDenied) }
        guard !Task.isCancelled,
              let initial = currentFrame(for: entry),
              initial.y >= -4, initial.y < 60
        else { return .completed(.entryNotFound) }

        let records = menuBarWindowRecords()
        guard let sourceWin = matchingMenuBarWindow(nearMidX: initial.center.x, in: records) else {
            return .completed(.entryNotFound)
        }

        let existingMenus = menuWindows(for: relatedPIDs, excludingPID: ownPID)
        let beforeAXKeys = axWindowIdentities(for: relatedPIDs)

        guard postOffscreenClickToControlCenter(source: sourceWin, rightClick: rightClick) else {
            return .completed(.actionFailed(code: AXError.failure.rawValue))
        }

        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(280)
        while !Task.isCancelled, clock.now < deadline {
            // Check movable popovers / floating MenuBarExtra windows FIRST: SwiftUI MenuBarExtra(.window)
            // popovers (such as WonderBox) render at layer 101 and would otherwise be mistaken for NSMenu.
            if let movedEl = findAndAnchorOpenedPopover(
                for: entry,
                relatedPIDs: relatedPIDs,
                beforeAXKeys: beforeAXKeys,
                anchor: popoverAnchor
            ) {
                try? await clock.sleep(for: .milliseconds(35))
                if !Task.isCancelled {
                    _ = anchorAXElement(movedEl, to: popoverAnchor)
                }
                // Verify real WindowServer bounds (not just AX cached frame): macOS 26 hard-locks
                // SwiftUI `MenuBarExtra(.window)` popups to their parent Layer-25 icon X coordinate
                // (e.g. WonderBox stays at x = -3870 despite AXPosition returning err = 0).
                if hasOffscreenLockedPopupWindow(for: relatedPIDs) {
                    _ = postOffscreenClickToControlCenter(source: sourceWin, rightClick: false)
                    await sleepMilliseconds(30, uninterruptible: true)
                    return .lockedOffscreenPopover
                }
                return .completed(.triggered)
            }

            let currentMenus = menuWindows(for: relatedPIDs, excludingPID: ownPID)
            let newMenus = currentMenus.subtracting(existingMenus)
            if !newMenus.isEmpty {
                if entry.hasNativeMenu {
                    dismissNativeMenuCleanly(for: entry)
                    await sleepMilliseconds(15, uninterruptible: true)
                    let nodes = readTopLevelMenuSync(for: entry)
                    if !nodes.isEmpty {
                        return .swappedStaticMenuToInPlace(nodes)
                    }
                }
                return .completed(.triggered)
            }

            try? await clock.sleep(for: .milliseconds(10))
        }

        return .completed(.triggered)
    }

    private static func hasOffscreenLockedPopupWindow(for relatedPIDs: Set<pid_t>) -> Bool {
        for window in onScreenWindows() {
            guard let winPID = window[kCGWindowOwnerPID as String] as? pid_t,
                  relatedPIDs.contains(winPID),
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer > 0,
                  let wid = window[kCGWindowNumber as String] as? CGWindowID,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            guard let liveRect = MenuBarWindowServer.screenRect(for: wid),
                  liveRect.width >= 80, liveRect.width < 680,
                  liveRect.height >= 60, liveRect.height < 760
            else { continue }
            if liveRect.minX < 0 {
                return true
            }
        }
        return false
    }

    /// Ultra-fast single-icon reveal reserved STRICTLY for WindowServer-locked off-screen popovers
    /// (e.g. SwiftUI `MenuBarExtra(.window)` like WonderBox):
    /// 1. Moves ONLY this 1 icon immediately onto the right bar (~114ms fast scromble, 50ms pickup).
    /// 2. Restores the user's cursor immediately, then triggers the popup via zero-cursor-move
    ///    `postToPid(ControlCenter)` (~130ms, zero second cursor warp!).
    /// 3. Once the popup closes and the user's mouse pauses briefly, hides the icon back behind the
    ///    separator by dragging the separator ON-SCREEN to the right of the icon (~105ms, ZERO
    ///    negative X coordinates, ZERO top-left `(0, 16)` cursor jump!).
    @concurrent
    static func fastRevealLockedPopoverAndClick(
        _ entry: StatusEntry,
        rightClick: Bool,
        relatedPIDs: Set<pid_t>,
        separatorFrame: CGRect?,
        rightBarMinX: CGFloat,
        safeZoneMinX: CGFloat,
        displays: DisplayGeometry
    ) async -> LockedPopoverRevealResult {
        guard AXIsProcessTrusted() else { return .failed(.accessibilityDenied) }
        guard !Task.isCancelled,
              let initial = currentFrame(for: entry),
              initial.y >= -4, initial.y < 60
        else { return .failed(.entryNotFound) }

        let records = menuBarWindowRecords()
        let sepWin = separatorWindow(hint: separatorFrame, in: records)
        let sepRightX = sepWin?.rect.maxX ?? separatorFrame?.maxX ?? rightBarMinX
        guard let sourceWin = matchingMenuBarWindow(nearMidX: initial.center.x, in: records) else {
            return .failed(.entryNotFound)
        }
        let sourceWID = CGWindowID(sourceWin.wid)

        // If already visibly on the right bar, click via zero-cursor-move postToPid without moving.
        if !displays.isOccluded(initial),
           initial.x >= Double(rightBarMinX) - 4,
           initial.x >= Double(sepRightX) - 8
        {
            let ok = postOffscreenClickToControlCenter(source: sourceWin, rightClick: rightClick)
            return .failed(ok ? .triggered : .actionFailed(code: AXError.failure.rawValue))
        }

        // Prefer the leftmost visible right-bar slot that sits clear of the expanded drawer
        // (on typical bars this is immediately adjacent to `sepWin`, enabling a single 105ms
        // on-screen `sepWin -> rightOf(icon)` return with zero negative coordinates).
        let visibleRightTargets = records
            .filter { $0.isOnScreen && $0.wid != sourceWin.wid && $0.wid != sepWin?.wid && $0.rect.minX >= sepRightX - 8 }
            .sorted { $0.rect.minX < $1.rect.minX }

        let clearOfDrawer = visibleRightTargets.filter { $0.rect.minX >= safeZoneMinX }
        let orderedTargets = clearOfDrawer.isEmpty ? visibleRightTargets : (clearOfDrawer + visibleRightTargets.filter { $0.rect.minX < safeZoneMinX })
        guard let targetWin = orderedTargets.first else {
            return .failed(.entryNotFound)
        }

        var landedRect: CGRect?
        for pickupMs in [50, 78] {
            guard !Task.isCancelled else { return .failed(.entryNotFound) }
            _ = await performFastScromble(
                sourceWID: sourceWID,
                targetWID: CGWindowID(targetWin.wid),
                ccPID: sourceWin.ownerPID,
                dropPoint: CGPoint(x: targetWin.rect.minX + 4, y: targetWin.rect.midY),
                pickupMs: pickupMs,
                uninterruptible: false
            )
            let clock = ContinuousClock()
            let deadline = clock.now + .milliseconds(140)
            while clock.now < deadline {
                if let live = MenuBarWindowServer.screenRect(for: sourceWID),
                   live.minY >= -4, live.minY < 60,
                   live.minX >= rightBarMinX - 4,
                   !displays.isOccluded(EntryRect(x: live.minX, y: live.minY, width: live.width, height: live.height))
                {
                    landedRect = live
                    break
                }
                await sleepMilliseconds(6, uninterruptible: true)
            }
            if landedRect != nil { break }
        }

        guard let landed = landedRect else {
            return .failed(.entryNotFound)
        }

        let existingPopups = lockedPopupWindows(for: relatedPIDs)
        let session = LockedPopoverRevealSession(
            entry: entry,
            sourceWindowID: sourceWID,
            ownerCCPID: sourceWin.ownerPID,
            relatedPIDs: relatedPIDs,
            separatorFrame: separatorFrame,
            existingPopupWindows: existingPopups
        )

        if Task.isCancelled {
            await restoreLockedPopoverBehindSeparator(session, waitForCursorPause: false)
            return .failed(.entryNotFound)
        }

        // Click the landed on-screen icon via zero-cursor-move `postToPid(ControlCenter)`!
        let landedRecord = MenuBarWindowRecord(
            wid: Int64(sourceWID),
            ownerPID: sourceWin.ownerPID,
            rect: landed,
            isOnScreen: true
        )
        guard postOffscreenClickToControlCenter(source: landedRecord, rightClick: rightClick) else {
            await restoreLockedPopoverBehindSeparator(session, waitForCursorPause: false)
            return .failed(.actionFailed(code: AXError.failure.rawValue))
        }

        return .revealed(session)
    }

    @concurrent
    static func clickLockedRevealIconZeroCursor(_ session: LockedPopoverRevealSession) async {
        guard let liveRect = MenuBarWindowServer.screenRect(for: session.sourceWindowID) else { return }
        let record = MenuBarWindowRecord(
            wid: Int64(session.sourceWindowID),
            ownerPID: session.ownerCCPID,
            rect: liveRect,
            isOnScreen: liveRect.minX >= 0
        )
        _ = postOffscreenClickToControlCenter(source: record, rightClick: false)
        await sleepMilliseconds(40, uninterruptible: true)
    }

    @concurrent
    static func watchForLockedPopoverDismissal(of session: LockedPopoverRevealSession) async {
        let clock = ContinuousClock()
        let started = clock.now
        let initialGrace = started + .milliseconds(750)
        let maxDeadline = started + .seconds(180)
        var sawPopup = false

        while !Task.isCancelled, clock.now < maxDeadline {
            do {
                try await clock.sleep(for: .milliseconds(110))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            if hasActiveLockedPopup(for: session) {
                sawPopup = true
            } else if sawPopup {
                // Brief settle so any button action inside the popup finishes cleanly before hiding.
                try? await clock.sleep(for: .milliseconds(90))
                return
            } else if clock.now >= initialGrace {
                return
            }
        }
    }

    /// Returns a temporarily revealed locked-popover icon behind the separator using a 100% ON-SCREEN
    /// drag (`sepWin` -> right of icon, ~105ms), completely eliminating any negative-X `(0, 16)`
    /// top-left cursor jump!
    @concurrent
    static func restoreLockedPopoverBehindSeparator(
        _ session: LockedPopoverRevealSession,
        waitForCursorPause: Bool = true
    ) async {
        if waitForCursorPause && !Task.isCancelled {
            let pauseDeadline = ContinuousClock.now + .milliseconds(450)
            while !Task.isCancelled, ContinuousClock.now < pauseDeadline {
                let idleSec = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
                if idleSec >= 0.18 {
                    break
                }
                try? await Task.sleep(for: .milliseconds(35))
            }
        }

        for round in 0..<3 {
            guard let liveRect = MenuBarWindowServer.screenRect(for: session.sourceWindowID),
                  liveRect.minY >= -4, liveRect.minY < 60
            else { return }

            let records = menuBarWindowRecords()
            let sepWin = separatorWindow(hint: session.separatorFrame, in: records)
            let sepRightX = sepWin?.rect.maxX ?? session.separatorFrame?.maxX ?? 0

            if liveRect.minX < 0 || (sepRightX > 0 && liveRect.minX < sepRightX - 10) {
                return
            }

            if let sepWin {
                // Check if any permanent right-bar item sits between `sepWin` and our revealed icon.
                let interveningRightItems = records
                    .filter {
                        $0.isOnScreen
                            && $0.wid != Int64(session.sourceWindowID)
                            && $0.wid != sepWin.wid
                            && $0.rect.minX >= sepWin.rect.maxX - 8
                            && $0.rect.maxX <= liveRect.minX + 8
                    }
                    .sorted { $0.rect.minX < $1.rect.minX }

                // If another permanent right-bar icon sits between `sepWin` and our icon, hop our icon
                // to the left of that leftmost permanent item first (still 100% on-screen!).
                if let leftmostPermanent = interveningRightItems.first {
                    _ = await performFastScromble(
                        sourceWID: session.sourceWindowID,
                        targetWID: CGWindowID(leftmostPermanent.wid),
                        ccPID: session.ownerCCPID,
                        dropPoint: CGPoint(x: leftmostPermanent.rect.minX + 4, y: leftmostPermanent.rect.midY),
                        pickupMs: 50,
                        uninterruptible: true
                    )
                }

                // Now drag `sepWin` onto the ON-SCREEN right edge of our icon (`maxX - 4, midY`):
                // ControlCenter swaps `sepWin` to the right of our icon, swallowing ONLY our icon
                // back to `x ≈ -3800` with ZERO negative coordinates and ZERO `(0, 16)` cursor jump!
                if let updatedRect = MenuBarWindowServer.screenRect(for: session.sourceWindowID),
                   updatedRect.minX >= 0
                {
                    _ = await performFastScromble(
                        sourceWID: CGWindowID(sepWin.wid),
                        targetWID: session.sourceWindowID,
                        ccPID: session.ownerCCPID,
                        dropPoint: CGPoint(x: updatedRect.maxX - 4, y: updatedRect.midY),
                        pickupMs: round == 0 ? 50 : 75,
                        uninterruptible: true
                    )
                    if let after = MenuBarWindowServer.screenRect(for: session.sourceWindowID),
                       after.minX < 0
                    {
                        return
                    }
                }
            }

            // Last-resort fallback only if on-screen separator swap did not complete.
            if round == 2,
               let sourceWin = records.first(where: { CGWindowID($0.wid) == session.sourceWindowID }),
               let fallbackTarget = hiddenReturnTargets(for: sourceWin, sepWin: sepWin, in: records).first
            {
                _ = await performScrombleTeleport(
                    source: sourceWin,
                    target: fallbackTarget,
                    placement: .leftOfTarget,
                    warpCursor: false,
                    manageCursorVisibility: true,
                    restoreCursor: true,
                    settle: true,
                    uninterruptible: true
                )
            } else {
                await sleepMilliseconds(60, uninterruptible: true)
            }
        }
        logger.warning("Could not return temporarily revealed locked-popover PID \(session.entry.pid).")
    }

    static func hasActiveLockedPopup(for session: LockedPopoverRevealSession) -> Bool {
        !lockedPopupWindows(for: session.relatedPIDs).isSubset(of: session.existingPopupWindows)
    }

    private static func lockedPopupWindows(for relatedPIDs: Set<pid_t>) -> Set<CGWindowID> {
        Set(onScreenWindows().compactMap { window in
            guard let winPID = window[kCGWindowOwnerPID as String] as? pid_t,
                  relatedPIDs.contains(winPID),
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = bounds["Width"], let height = bounds["Height"],
                  width >= 60, height >= 50,
                  layer != 25 || height > 46,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    /// Low-latency Command+Click move verified on macOS 26.5.2 (~105–114ms total, cursor restored
    /// immediately after mouseUp within ~85ms, always using strictly positive on-screen coordinates).
    @discardableResult
    private static func performFastScromble(
        sourceWID: CGWindowID,
        targetWID: CGWindowID,
        ccPID: pid_t,
        dropPoint: CGPoint,
        pickupMs: Int,
        uninterruptible: Bool
    ) async -> Bool {
        let savedCursor = CGEvent(source: nil)?.location
        guard let eventSource = CGEventSource(stateID: .combinedSessionState) else { return false }
        eventSource.localEventsSuppressionInterval = 0
        let permitAll: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        eventSource.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateRemoteMouseDrag)
        eventSource.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateSuppressionInterval)

        let initialOrigin = MenuBarWindowServer.screenRect(for: sourceWID)?.origin ?? .zero
        MenuBarWindowServer.hideCursor()
        CGAssociateMouseAndMouseCursorPosition(0)
        var restored = false
        let restoreNow = {
            guard !restored else { return }
            restored = true
            if let savedCursor {
                CGWarpMouseCursorPosition(savedCursor)
            }
            CGAssociateMouseAndMouseCursorPosition(1)
            MenuBarWindowServer.showCursor()
        }
        defer { restoreNow() }

        func post(_ type: CGEventType, flags: CGEventFlags, wid: CGWindowID) {
            guard let ev = CGEvent(
                mouseEventSource: eventSource,
                mouseType: type,
                mouseCursorPosition: dropPoint,
                mouseButton: .left
            ) else { return }
            ev.flags = flags
            ev.setIntegerValueField(.eventSourceUserData, value: 0x4E49)
            ev.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(ccPID))
            if let f = CGEventField(rawValue: 0x33) {
                ev.setIntegerValueField(f, value: Int64(wid))
            }
            ev.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(wid))
            ev.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(wid))
            if type == .leftMouseDown {
                ev.setIntegerValueField(.mouseEventClickState, value: 1)
            }
            ev.post(tap: .cgSessionEventTap)
            Thread.sleep(forTimeInterval: 0.006)
            ev.postToPid(ccPID)
        }

        CGWarpMouseCursorPosition(dropPoint)
        await sleepMilliseconds(5, uninterruptible: uninterruptible)
        post(.leftMouseDown, flags: .maskCommand, wid: sourceWID)
        await sleepMilliseconds(pickupMs, uninterruptible: uninterruptible)
        post(.leftMouseUp, flags: [], wid: targetWID)
        await sleepMilliseconds(12, uninterruptible: uninterruptible)
        post(.leftMouseUp, flags: [], wid: targetWID)
        await sleepMilliseconds(6, uninterruptible: true)
        restoreNow()

        let finalOrigin = await waitForWindowOriginChange(
            wid: sourceWID,
            from: initialOrigin,
            timeoutMs: 110,
            minWaitMs: 10,
            uninterruptible: uninterruptible
        )
        return abs(finalOrigin.x - initialOrigin.x) > 1.5
    }

    private static func postOffscreenClickToControlCenter(
        source: MenuBarWindowRecord,
        rightClick: Bool
    ) -> Bool {
        guard let eventSource = CGEventSource(stateID: .combinedSessionState) else { return false }
        let liveRect = MenuBarWindowServer.screenRect(for: CGWindowID(source.wid)) ?? source.rect
        let pt = CGPoint(x: liveRect.midX, y: liveRect.midY)
        guard let down = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .leftMouseDown,
            mouseCursorPosition: pt,
            mouseButton: .left
        ), let up = CGEvent(
            mouseEventSource: eventSource,
            mouseType: .leftMouseUp,
            mouseCursorPosition: pt,
            mouseButton: .left
        ) else { return false }

        let flags: CGEventFlags = rightClick ? .maskControl : []
        for ev in [down, up] {
            ev.flags = flags
            ev.setIntegerValueField(.eventSourceUserData, value: 0x4E49)
            ev.setIntegerValueField(.mouseEventClickState, value: 1)
            ev.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(source.ownerPID))
            if let f = CGEventField(rawValue: 0x33) {
                ev.setIntegerValueField(f, value: source.wid)
            }
            ev.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: source.wid)
            ev.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: source.wid)
        }
        // Posting directly to ControlCenter's Mach port moves the hardware cursor by strictly 0.0px.
        down.postToPid(source.ownerPID)
        Thread.sleep(forTimeInterval: 0.020)
        up.postToPid(source.ownerPID)
        return true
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

    private struct MenuBarWindowRecord: Sendable {
        let wid: Int64
        let ownerPID: pid_t
        let rect: CGRect
        let isOnScreen: Bool
    }

    @concurrent
    static func teleportEntryAcrossSeparator(
        _ entry: StatusEntry,
        toVisibleRightBar: Bool,
        separatorFrame: CGRect?,
        rightBarMinX: CGFloat,
        screenWidth: CGFloat
    ) async -> MenuBarMoveOutcome {
        guard AXIsProcessTrusted(), !Task.isCancelled else { return .failed }
        guard let current = currentFrame(for: entry) else { return .failed }

        // Items unmounted by macOS 26 ControlCenter capacity limit sit off-bar (y >= 60, typically y = 981)
        // with no layer-25 window. Update their NSStatusItem Preferred Position so next relaunch puts them on the right bar.
        if current.y < -4 || current.y >= 60 {
            guard toVisibleRightBar else { return .moved }
            let sepRightX = separatorFrame?.maxX ?? max(rightBarMinX + 40, screenWidth - 480)
            let desiredOffset = max(210.0, min(460.0, Double(screenWidth - sepRightX) - 34.0))
            return writePreferredPosition(desiredOffset, for: entry) ? .scheduledPreferredPositionOnRelaunch : .failed
        }

        let records = menuBarWindowRecords()
        guard let sourceWin = matchingMenuBarWindow(nearMidX: current.center.x, in: records) else {
            return .failed
        }

        let sepWin = separatorWindow(hint: separatorFrame, in: records)
        let sepRightX = sepWin?.rect.maxX ?? separatorFrame?.maxX ?? rightBarMinX

        if toVisibleRightBar {
            if current.x >= Double(sepRightX) - 8 && current.x >= Double(rightBarMinX) - 4 {
                return .moved
            }
            // Pick visible on-screen items to the right of our separator (leftmost first, excluding clock).
            let visibleRightTargets = records
                .filter { $0.isOnScreen && $0.wid != sourceWin.wid && $0.wid != sepWin?.wid && $0.rect.minX >= sepRightX - 8 }
                .sorted { $0.rect.minX < $1.rect.minX }

            guard !visibleRightTargets.isEmpty else { return .failed }

            for targetWin in visibleRightTargets.prefix(2) {
                let moved = await performScrombleTeleport(
                    source: sourceWin,
                    target: targetWin,
                    placement: .leftOfTarget,
                    warpCursor: true
                )
                if moved,
                   let after = currentFrame(for: entry),
                   after.y >= -4, after.y < 60,
                   after.x >= Double(rightBarMinX) - 12
                {
                    return .moved
                }
            }
            return .failed
        } else {
            if current.x < 0 || current.x < Double(sepRightX) - 20 {
                return .moved
            }
            let hiddenTargets = hiddenReturnTargets(for: sourceWin, sepWin: sepWin, in: records)
            guard !hiddenTargets.isEmpty else { return .failed }

            for targetWin in hiddenTargets {
                // Never warp cursor for off-screen targets: CGWarpMouseCursorPosition clamps under the Apple Menu.
                _ = await performScrombleTeleport(
                    source: sourceWin,
                    target: targetWin,
                    placement: .leftOfTarget,
                    warpCursor: targetWin.isOnScreen
                )
                if let after = currentFrame(for: entry), after.x < 0 || after.x < Double(sepRightX) - 10 {
                    return .moved
                }
            }
            return .failed
        }
    }

    private static func hiddenReturnTargets(
        for sourceWin: MenuBarWindowRecord,
        sepWin: MenuBarWindowRecord?,
        in records: [MenuBarWindowRecord]
    ) -> [MenuBarWindowRecord] {
        var targets: [MenuBarWindowRecord] = []
        if let sepWin {
            if let hiddenLeftNeighbor = records
                .filter({ $0.wid != sourceWin.wid && $0.wid != sepWin.wid && $0.rect.maxX <= sepWin.rect.minX + 16 })
                .sorted(by: { $0.rect.maxX > $1.rect.maxX })
                .first
            {
                targets.append(hiddenLeftNeighbor)
            }
            targets.append(sepWin)
        } else if let offscreen = records
            .filter({ !$0.isOnScreen && $0.wid != sourceWin.wid && $0.rect.minX < 0 })
            .sorted(by: { $0.rect.maxX > $1.rect.maxX })
            .first
        {
            targets.append(offscreen)
        }
        return targets
    }

    @concurrent
    static func teleportEntry(_ source: StatusEntry, relativeTo target: StatusEntry, placeRight: Bool) async -> Bool {
        guard AXIsProcessTrusted(), !Task.isCancelled else { return false }
        guard let sourceFrame = currentFrame(for: source),
              let targetFrame = currentFrame(for: target),
              sourceFrame.y >= -4, sourceFrame.y < 60,
              targetFrame.y >= -4, targetFrame.y < 60
        else { return false }

        let records = menuBarWindowRecords()
        guard let sourceWin = matchingMenuBarWindow(nearMidX: sourceFrame.center.x, in: records),
              let targetWin = matchingMenuBarWindow(nearMidX: targetFrame.center.x, in: records),
              sourceWin.wid != targetWin.wid
        else { return false }

        let moved = await performScrombleTeleport(
            source: sourceWin,
            target: targetWin,
            placement: placeRight ? .rightOfTarget : .leftOfTarget,
            warpCursor: targetWin.isOnScreen
        )
        return moved
    }

    /// Computes interior drop coordinates cleanly inside the target status bar window
    /// (benchmarked 100% reliable on macOS 26.5.2, avoiding the 0px seam at `target.minX`).
    private static func targetDragPoints(
        source: CGRect,
        target: CGRect,
        placement: MovePlacement
    ) -> (start: CGPoint, end: CGPoint) {
        let x: CGFloat = switch placement {
        case .leftOfTarget: target.minX + 4
        case .rightOfTarget: target.maxX - 4
        }
        let pt = CGPoint(x: x, y: target.midY)
        return (pt, pt)
    }

    /// Dual-delivered Command+Click teleport verified on macOS 26.5.2 Tahoe:
    /// - Hides & decouples the cursor via `SetsCursorInBackground` + `CGDisplayHideCursor` and ALWAYS
    ///   restores the saved cursor right after `mouseUp` so the pointer never jumps to `(0, 16)`.
    /// - Uses interior drop coordinates (`target.minX + 4`) and an 80ms drag-pickup window proven
    ///   100% reliable against ControlCenter on macOS 26.5.2.
    @discardableResult
    private static func performScrombleTeleport(
        source: MenuBarWindowRecord,
        target: MenuBarWindowRecord,
        placement: MovePlacement,
        warpCursor: Bool,
        manageCursorVisibility: Bool = true,
        restoreCursor: Bool = true,
        settle: Bool = true,
        uninterruptible: Bool = false
    ) async -> Bool {
        // ALWAYS save the user's cursor when restoreCursor is true—even when warpCursor is false—
        // because posting off-screen coordinates (e.g. x = -3805) to .cgSessionEventTap causes
        // WindowServer to clamp the hardware cursor to (0, 16) at the top-left corner of the screen!
        let savedCursor = restoreCursor ? CGEvent(source: nil)?.location : nil
        guard let eventSource = CGEventSource(stateID: .combinedSessionState) else { return false }
        eventSource.localEventsSuppressionInterval = 0
        let permitAll: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        eventSource.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateRemoteMouseDrag)
        eventSource.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateSuppressionInterval)

        let sourceWID = CGWindowID(source.wid)
        let targetWID = CGWindowID(target.wid)
        let liveSourceRect = MenuBarWindowServer.screenRect(for: sourceWID) ?? source.rect
        let liveTargetRect = MenuBarWindowServer.screenRect(for: targetWID) ?? target.rect
        let points = targetDragPoints(source: liveSourceRect, target: liveTargetRect, placement: placement)

        if manageCursorVisibility {
            MenuBarWindowServer.hideCursor()
            CGAssociateMouseAndMouseCursorPosition(0)
        }
        var didRestoreCursor = false
        let restoreCursorNow = {
            guard !didRestoreCursor else { return }
            didRestoreCursor = true
            if let savedCursor {
                CGWarpMouseCursorPosition(savedCursor)
            }
            if manageCursorVisibility {
                CGAssociateMouseAndMouseCursorPosition(1)
                MenuBarWindowServer.showCursor()
            }
        }
        defer { restoreCursorNow() }

        func scromble(type: CGEventType, flags: CGEventFlags, wid: Int64, location: CGPoint) {
            guard let event = CGEvent(
                mouseEventSource: eventSource,
                mouseType: type,
                mouseCursorPosition: location,
                mouseButton: .left
            ) else { return }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: 0x4E49)
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(source.ownerPID))
            if let windowIDField = CGEventField(rawValue: 0x33) {
                event.setIntegerValueField(windowIDField, value: wid)
            }
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: wid)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: wid)
            if type == .leftMouseDown {
                event.setIntegerValueField(.mouseEventClickState, value: 1)
            }
            event.post(tap: .cgSessionEventTap)
            Thread.sleep(forTimeInterval: 0.012)
            event.postToPid(source.ownerPID)
        }

        if warpCursor {
            CGWarpMouseCursorPosition(points.start)
            await sleepMilliseconds(15, uninterruptible: uninterruptible)
        }

        let initialOrigin = liveSourceRect.origin
        scromble(type: .leftMouseDown, flags: .maskCommand, wid: source.wid, location: points.start)
        await sleepMilliseconds(80, uninterruptible: uninterruptible)

        // Double mouseUp prevents ControlCenter from leaving the item in an active drag state.
        scromble(type: .leftMouseUp, flags: [], wid: target.wid, location: points.end)
        await sleepMilliseconds(18, uninterruptible: uninterruptible)
        scromble(type: .leftMouseUp, flags: [], wid: target.wid, location: points.end)

        // Restore the user's cursor IMMEDIATELY after posting mouseUp instead of waiting for settle,
        // preventing any perceptible cursor freeze or top-left clamping.
        await sleepMilliseconds(10, uninterruptible: true)
        restoreCursorNow()

        let finalOrigin = await waitForWindowOriginChange(
            wid: sourceWID,
            from: initialOrigin,
            timeoutMs: 120,
            minWaitMs: 15,
            uninterruptible: uninterruptible
        )

        if settle {
            await sleepMilliseconds(40, uninterruptible: true)
        }
        return abs(finalOrigin.x - initialOrigin.x) > 1.5
    }

    private static func waitForWindowOriginChange(
        wid: CGWindowID,
        from previousOrigin: CGPoint,
        timeoutMs: Int,
        minWaitMs: Int,
        uninterruptible: Bool
    ) async -> CGPoint {
        let clock = ContinuousClock()
        let started = clock.now
        let minDeadline = started + .milliseconds(minWaitMs)
        let maxDeadline = started + .milliseconds(timeoutMs)
        var latest = previousOrigin

        while clock.now < maxDeadline {
            if let rect = MenuBarWindowServer.screenRect(for: wid) {
                latest = rect.origin
                if abs(latest.x - previousOrigin.x) > 1.5 && clock.now >= minDeadline {
                    return latest
                }
            }
            await sleepMilliseconds(8, uninterruptible: uninterruptible)
        }
        if let rect = MenuBarWindowServer.screenRect(for: wid) {
            latest = rect.origin
        }
        return latest
    }

    private static func sleepMilliseconds(_ milliseconds: Int, uninterruptible: Bool) async {
        if uninterruptible {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(milliseconds)) {
                    continuation.resume()
                }
            }
        } else {
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }
    }

    private static func menuBarWindowRecords() -> [MenuBarWindowRecord] {
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 25,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let wid = w[kCGWindowNumber as String] as? Int64,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  y >= -4, y < 60, width >= 10, height >= 16, height <= 46
            else { return nil }
            let onScreen = w[kCGWindowIsOnscreen as String] as? Bool ?? false
            return MenuBarWindowRecord(
                wid: wid,
                ownerPID: pid,
                rect: CGRect(x: x, y: y, width: width, height: height),
                isOnScreen: onScreen
            )
        }
    }

    private static func matchingMenuBarWindow(nearMidX targetMidX: CGFloat, in records: [MenuBarWindowRecord]) -> MenuBarWindowRecord? {
        records
            .filter { $0.rect.width < 1000 && abs($0.rect.midX - targetMidX) <= 10 }
            .min { abs($0.rect.midX - targetMidX) < abs($1.rect.midX - targetMidX) }
    }

    private static func separatorWindow(hint: CGRect?, in records: [MenuBarWindowRecord]) -> MenuBarWindowRecord? {
        if let wide = records.first(where: { $0.rect.width > 1000 }) {
            return wide
        }
        guard let hint else { return nil }
        return records
            .filter { abs($0.rect.maxX - hint.maxX) <= 10 }
            .min { abs($0.rect.maxX - hint.maxX) < abs($1.rect.maxX - hint.maxX) }
    }

    private static func writePreferredPosition(_ offset: Double, for entry: StatusEntry) -> Bool {
        guard let bundleID = entry.bundleIdentifier, !bundleID.isEmpty,
              let defaults = UserDefaults(suiteName: bundleID)
        else { return false }
        let existingKeys = defaults.dictionaryRepresentation().keys.filter {
            $0.hasPrefix("NSStatusItem Preferred Position ")
        }
        let targetKeys = existingKeys.isEmpty ? ["NSStatusItem Preferred Position Item-0"] : Array(existingKeys)
        for key in targetKeys {
            defaults.set(offset, forKey: key)
        }
        defaults.synchronize()
        return true
    }

    @concurrent
    static func nativeClick(for entry: StatusEntry, button: CGMouseButton, displays: DisplayGeometry) async -> TriggerOutcome {
        guard AXIsProcessTrusted() else { return .accessibilityDenied }
        guard !Task.isCancelled,
              let current = currentFrame(for: entry),
              current.y >= -4, current.y < 60,
              !displays.isOccluded(current)
        else { return .entryNotFound }

        let records = menuBarWindowRecords()
        let matched = matchingMenuBarWindow(nearMidX: current.center.x, in: records)

        // Left-click on a visible right-bar item also uses zero-cursor-move `postToPid(ControlCenter)`.
        if button == .left, let matched {
            return postOffscreenClickToControlCenter(source: matched, rightClick: false)
                ? .triggered
                : .actionFailed(code: AXError.failure.rawValue)
        }

        let clickPoint: CGPoint = if let matched,
                                     let liveRect = MenuBarWindowServer.screenRect(for: CGWindowID(matched.wid)) {
            CGPoint(x: liveRect.midX, y: liveRect.midY)
        } else {
            current.center
        }
        guard !Task.isCancelled, let savedCursor = CGEvent(source: nil)?.location else {
            return .actionFailed(code: AXError.failure.rawValue)
        }

        MenuBarWindowServer.hideCursor()
        CGAssociateMouseAndMouseCursorPosition(0)
        defer {
            CGWarpMouseCursorPosition(savedCursor)
            CGAssociateMouseAndMouseCursorPosition(1)
            MenuBarWindowServer.showCursor()
        }

        let didClick = click(at: clickPoint, button: button)
        await sleepMilliseconds(15, uninterruptible: true)
        return didClick ? .triggered : .actionFailed(code: AXError.failure.rawValue)
    }

    /// Dismisses a freshly opened off-screen native `NSMenu` with zero cursor movement and zero
    /// stray keyboard events: prefers `kAXCancelAction` directly on the `AXMenu` element (empirically
    /// verified `AXError.success` on macOS 26.5.2), falling back to a `0x4E49`-tagged Escape only if unsupported.
    private static func dismissNativeMenuCleanly(for entry: StatusEntry) {
        if let item = matchingItem(for: entry),
           let menu = children(of: item).first,
           string(kAXRoleAttribute, of: menu) == kAXMenuRole
        {
            AXUIElementSetMessagingTimeout(menu, 0.15)
            if AXUIElementPerformAction(menu, kAXCancelAction as CFString) == .success {
                return
            }
        }
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 0x35, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 0x35, keyDown: false)
        down?.setIntegerValueField(.eventSourceUserData, value: 0x4E49)
        up?.setIntegerValueField(.eventSourceUserData, value: 0x4E49)
        down?.postToPid(entry.pid)
        down?.post(tap: .cgSessionEventTap)
        Thread.sleep(forTimeInterval: 0.015)
        up?.postToPid(entry.pid)
        up?.post(tap: .cgSessionEventTap)
    }

    private static func currentFrame(for entry: StatusEntry) -> EntryRect? {
        guard let item = matchingItem(for: entry), let frame = frame(of: item), !frame.isEmpty else { return nil }
        return frame
    }

    /// Returns on-screen menu-layer (`>= 100`) windows owned strictly by `relatedPIDs`
    /// (preventing false positives from unrelated `Window Server` tooltips/overlays).
    private static func menuWindows(for relatedPIDs: Set<pid_t>, excludingPID ownPID: pid_t) -> Set<CGWindowID> {
        Set(onScreenWindows().compactMap { window in
            guard let winPID = window[kCGWindowOwnerPID as String] as? pid_t,
                  winPID != ownPID,
                  relatedPIDs.contains(winPID),
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer >= 100,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) >= 24, (bounds["Height"] ?? 0) >= 20,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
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
        // Cursor is already hidden & decoupled by the caller; let WindowServer route cleanly
        // through ControlCenter's Layer-25 window without forging eventTargetUnixProcessID.
        CGWarpMouseCursorPosition(point)
        Thread.sleep(forTimeInterval: 0.015)
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.020)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func mouseEvent(
        _ type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, flags: CGEventFlags = []
    ) -> CGEvent? {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.flags = flags
        event?.setIntegerValueField(.eventSourceUserData, value: 0x4E49)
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
