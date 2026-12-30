import AppKit
import ApplicationServices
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

    func pressMirroredMenuItem(for entry: StatusEntry, path: [Int]) async -> TriggerOutcome {
        await AccessibilityWorker.pressMenuItem(for: entry, path: path)
    }

    func triggerPrimaryAction(for entry: StatusEntry) async -> TriggerOutcome {
        await AccessibilityWorker.pressPrimary(for: entry, acceptPopoverTimeout: true)
    }

    func triggerRightClickOnVisibleItem(for entry: StatusEntry) async -> TriggerOutcome {
        await AccessibilityWorker.rightClick(for: entry, displays: DisplayGeometry.current())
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
                let destPt = CGPoint(x: targetWin.rect.minX + 4, y: targetWin.rect.midY)
                await performScrombleTeleport(
                    source: sourceWin,
                    target: targetWin,
                    destPoint: destPt,
                    warpCursor: true
                )
                if let after = currentFrame(for: entry),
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
            let targetWin: MenuBarWindowRecord?
            if let sepWin {
                // Prefer the rightmost hidden neighbor already sitting left of our separator;
                // otherwise target the left edge of the separator itself.
                let hiddenLeftNeighbor = records
                    .filter { $0.wid != sourceWin.wid && $0.wid != sepWin.wid && $0.rect.maxX <= sepWin.rect.minX + 16 }
                    .sorted { $0.rect.maxX > $1.rect.maxX }
                    .first
                targetWin = hiddenLeftNeighbor ?? sepWin
            } else {
                targetWin = records
                    .filter { !$0.isOnScreen && $0.wid != sourceWin.wid && $0.rect.minX < 0 }
                    .sorted { $0.rect.maxX > $1.rect.maxX }
                    .first
            }

            guard let targetWin else { return .failed }
            // Never warp cursor for off-screen targets: CGWarpMouseCursorPosition clamps under the Apple Menu.
            let destPt = CGPoint(x: targetWin.rect.minX + 4, y: targetWin.rect.midY)
            await performScrombleTeleport(
                source: sourceWin,
                target: targetWin,
                destPoint: destPt,
                warpCursor: targetWin.isOnScreen
            )
            if let after = currentFrame(for: entry), after.x < 0 || after.x < Double(sepRightX) - 10 {
                return .moved
            }
            return .failed
        }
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

        let destX = placeRight ? targetWin.rect.maxX - 4 : targetWin.rect.minX + 4
        let destPt = CGPoint(x: destX, y: targetWin.rect.midY)
        await performScrombleTeleport(
            source: sourceWin,
            target: targetWin,
            destPoint: destPt,
            warpCursor: targetWin.isOnScreen
        )
        return true
    }

    /// Dual-delivered Command+Click teleport verified on macOS 26.5.2 Tahoe:
    /// stamps `windowID` (0x33), `mouseEventWindowUnderMousePointer`, and `eventTargetUnixProcessID`
    /// and posts to both `.cgSessionEventTap` and the ControlCenter host PID, enabling zero-flicker
    /// relocation even from under the hardware notch or behind our off-screen wide separator.
    private static func performScrombleTeleport(
        source: MenuBarWindowRecord,
        target: MenuBarWindowRecord,
        destPoint: CGPoint,
        warpCursor: Bool
    ) async {
        let savedCursor = warpCursor ? CGEvent(source: nil)?.location : nil
        guard let eventSource = CGEventSource(stateID: .combinedSessionState) else { return }
        eventSource.localEventsSuppressionInterval = 0
        let permitAll: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        eventSource.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateRemoteMouseDrag)
        eventSource.setLocalEventsFilterDuringSuppressionState(permitAll, state: .eventSuppressionStateSuppressionInterval)

        func scromble(type: CGEventType, flags: CGEventFlags, wid: Int64) {
            guard let event = CGEvent(
                mouseEventSource: eventSource,
                mouseType: type,
                mouseCursorPosition: destPoint,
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
            Thread.sleep(forTimeInterval: 0.015)
            event.postToPid(source.ownerPID)
        }

        if warpCursor {
            CGWarpMouseCursorPosition(destPoint)
            try? await Task.sleep(for: .milliseconds(25))
        }

        scromble(type: .leftMouseDown, flags: .maskCommand, wid: source.wid)
        try? await Task.sleep(for: .milliseconds(115))
        scromble(type: .leftMouseUp, flags: [], wid: target.wid)
        try? await Task.sleep(for: .milliseconds(25))
        scromble(type: .leftMouseUp, flags: [], wid: target.wid)

        if let savedCursor {
            CGWarpMouseCursorPosition(savedCursor)
        }
        await settleDrag()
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
