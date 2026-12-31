import Foundation

/// Stable cross-session identity of a Status Entry, independent of PID and top-bar coordinates.
public struct StatusEntryID: RawRepresentable, Hashable, Codable, Sendable, Comparable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(bundleIdentifier: String?, appName: String, axIdentifier: String, itemIndex: Int) {
        let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ownerKey = trimmedBundle.isEmpty
            ? "app:\(appName.trimmingCharacters(in: .whitespacesAndNewlines))"
            : trimmedBundle
        let trimmedAXID = axIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let itemKey = trimmedAXID.isEmpty ? "idx:\(itemIndex)" : trimmedAXID
        self.rawValue = "\(ownerKey)#\(itemKey)"
    }

    public static func < (lhs: StatusEntryID, rhs: StatusEntryID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct EntryRect: Equatable, Codable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isEmpty: Bool {
        width <= 0 || height <= 0
    }
}

/// Snapshot node of a target status item's Accessibility menu tree for in-place Mirrored Menu rendering.
public struct MirroredMenuNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let path: [Int]
    public let title: String
    public let isSeparator: Bool
    public let isEnabled: Bool
    public let markChar: String
    public let hasSubmenu: Bool
    public let children: [MirroredMenuNode]

    public init(
        path: [Int],
        title: String,
        isSeparator: Bool,
        isEnabled: Bool,
        markChar: String = "",
        hasSubmenu: Bool = false,
        children: [MirroredMenuNode] = []
    ) {
        self.id = path.map(String.init).joined(separator: ".")
        self.path = path
        self.title = title
        self.isSeparator = isSeparator
        self.isEnabled = isEnabled
        self.markChar = markChar
        self.hasSubmenu = hasSubmenu || !children.isEmpty
        self.children = children
    }
}

public struct StatusEntry: Identifiable, Equatable, Sendable {
    public let id: StatusEntryID
    public let pid: Int32
    public let bundleIdentifier: String?
    public let appBundlePath: String?
    public let appName: String
    public let itemIndex: Int
    public let axIdentifier: String
    public let axTitle: String
    public let axDescription: String
    public let frame: EntryRect
    public let isOccludedByNotch: Bool
    public let isSystemItem: Bool
    public let hasNativeMenu: Bool
    public let badgeText: String?

    public init(
        id: StatusEntryID,
        pid: Int32,
        bundleIdentifier: String?,
        appBundlePath: String? = nil,
        appName: String,
        itemIndex: Int,
        axIdentifier: String,
        axTitle: String,
        axDescription: String,
        frame: EntryRect,
        isOccludedByNotch: Bool,
        isSystemItem: Bool,
        hasNativeMenu: Bool = false,
        badgeText: String? = nil
    ) {
        self.id = id
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appBundlePath = AppBundlePath.enclosingAppPath(appBundlePath)
        self.appName = appName
        self.itemIndex = itemIndex
        self.axIdentifier = axIdentifier
        self.axTitle = axTitle
        self.axDescription = axDescription
        self.frame = frame
        self.isOccludedByNotch = isOccludedByNotch
        self.isSystemItem = isSystemItem
        self.hasNativeMenu = hasNativeMenu
        self.badgeText = badgeText ?? BadgeFormatter.badge(
            title: axTitle,
            description: axDescription,
            appName: appName
        )
    }

    public var tooltipText: String {
        var parts: [String] = [appName]
        let cleanDesc = axDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = axTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanDesc.isEmpty && cleanDesc.caseInsensitiveCompare(appName) != .orderedSame {
            parts.append(cleanDesc)
        } else if !cleanTitle.isEmpty
            && cleanTitle.caseInsensitiveCompare(appName) != .orderedSame
            && !BadgeFormatter.isGenericNoise(cleanTitle)
        {
            parts.append(cleanTitle)
        }
        if isOccludedByNotch {
            parts.append("（已被刘海隐藏）")
        }
        return parts.joined(separator: " · ")
    }

    /// Matches a running application (such as the frontmost app) against this status entry by either
    /// enclosing `.app` bundle path (bridging helpers like `Lark Helper.app` -> `/Applications/Lark.app`)
    /// or direct bundle identifier.
    public func matchesApplication(bundlePath: String?, bundleIdentifier: String?) -> Bool {
        if let entryPath = appBundlePath,
           let targetPath = AppBundlePath.enclosingAppPath(bundlePath),
           entryPath == targetPath
        {
            return true
        }
        if let entryBundleID = self.bundleIdentifier,
           !entryBundleID.isEmpty,
           let targetBundleID = bundleIdentifier,
           !targetBundleID.isEmpty,
           entryBundleID == targetBundleID
        {
            return true
        }
        return false
    }
}

public enum BadgeFormatter {
    private static let genericTokens: Set<String> = [
        "menu", "status", "icon", "item", "button", "extra", "menubar"
    ]

    public static func isGenericNoise(_ text: String) -> Bool {
        genericTokens.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isPureCount(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let stripped = trimmed.hasSuffix("+") ? String(trimmed.dropLast()) : trimmed
        return !stripped.isEmpty && stripped.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func badge(title: String, description: String, appName: String) -> String? {
        let trimmedApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = sanitize(title)
        if !cleanTitle.isEmpty,
           !isGenericNoise(cleanTitle),
           !isPureCount(cleanTitle),
           cleanTitle.caseInsensitiveCompare(trimmedApp) != .orderedSame
        {
            return String(cleanTitle.prefix(5))
        }

        let cleanDesc = sanitize(description)
        if !cleanDesc.isEmpty,
           cleanDesc.count <= 5,
           !isGenericNoise(cleanDesc),
           !isPureCount(cleanDesc),
           cleanDesc.caseInsensitiveCompare(trimmedApp) != .orderedSame
        {
            return cleanDesc
        }
        return nil
    }

    private static func sanitize(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum AppBundlePath {
    public static func enclosingAppPath(_ rawPath: String?) -> String? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let components = standardized.split(separator: "/", omittingEmptySubsequences: true)
        var built = ""
        for component in components {
            built += "/\(component)"
            if component.lowercased().hasSuffix(".app") {
                return built
            }
        }
        return standardized
    }
}

public enum NotificationBadge: Equatable, Sendable {
    case none
    case dot
    case count(Int)

    public var displayText: String? {
        switch self {
        case .none: nil
        case .dot: ""
        case .count(let value): value > 99 ? "99+" : "\(value)"
        }
    }

    public var numericValue: Int {
        switch self {
        case .count(let value): max(0, value)
        case .dot: 1
        case .none: 0
        }
    }

    public static func parse(_ rawLabel: String?) -> Self {
        guard let rawLabel else { return .none }
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }
        let digitsOnly = trimmed.filter(\.isNumber)
        if !digitsOnly.isEmpty, let number = Int(digitsOnly), number > 0 {
            return .count(number)
        }
        if trimmed == "0" { return .none }
        return .dot
    }

    public static func aggregate(_ badges: [Self]) -> Self {
        var total = 0
        var hasDot = false
        for badge in badges {
            switch badge {
            case .none: break
            case .dot: hasDot = true
            case .count(let n) where n > 0: total += n
            case .count: break
            }
        }
        if total > 0 { return .count(total) }
        return hasDot ? .dot : .none
    }
}

public enum TriggerOutcome: Equatable, Sendable {
    case mirroredMenuOpened(itemCount: Int)
    case mirroredMenuItemPressed(title: String)
    case triggered
    case temporarilyRevealedAndTriggered
    case activatedOwningApp
    case accessibilityDenied
    case entryNotFound
    case actionFailed(code: Int32)
}

/// Filters out system services, XPC helpers, and browser/Electron renderers that never expose
/// third-party status bar items, while preserving tray helper apps such as `Lark Helper`.
public enum StatusDiscoveryFilter {
    private static let systemBundles: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.TextInputMenuAgent",
        "com.apple.Spotlight",
        "com.apple.Siri",
        "com.apple.notificationcenterui",
    ]

    private static let skippedBundlePrefixes: [String] = [
        "com.apple.WebKit.",
        "com.apple.dock.",
    ]

    private static let skippedSystemPathPrefixes: [String] = [
        "/System/Library/CoreServices/",
        "/System/Library/PrivateFrameworks/",
        "/System/Library/Frameworks/",
        "/System/Volumes/Preboot/Cryptexes/OS/System/Library/",
        "/System/Volumes/Preboot/Cryptexes/Incoming/OS/System/Library/",
    ]

    private static let workerBundleSuffixes: [String] = [
        ".renderer",
        ".gpu",
        ".plugin",
        ".network",
        ".storage",
        ".utility",
    ]

    private static let workerNameSuffixes: [String] = [
        " (Renderer)",
        " (GPU)",
        " (Plugin)",
    ]

    public static func isSystemItem(bundleIdentifier: String?, bundlePath: String?) -> Bool {
        if bundlePath?.hasPrefix("/System/Library/CoreServices/") == true {
            return true
        }
        if let bundleIdentifier, systemBundles.contains(bundleIdentifier) {
            return true
        }
        return false
    }

    public static func shouldSkipDiscovery(
        bundleIdentifier: String?,
        bundlePath: String?,
        appName: String
    ) -> Bool {
        if isSystemItem(bundleIdentifier: bundleIdentifier, bundlePath: bundlePath) {
            return true
        }
        if let path = bundlePath {
            if path.hasSuffix(".xpc") {
                return true
            }
            if skippedSystemPathPrefixes.contains(where: { path.hasPrefix($0) }) {
                return true
            }
        }
        if let bundleIdentifier {
            if skippedBundlePrefixes.contains(where: { bundleIdentifier.hasPrefix($0) }) {
                return true
            }
            let lower = bundleIdentifier.lowercased()
            if workerBundleSuffixes.contains(where: { lower.hasSuffix($0) }) {
                return true
            }
        }
        if workerNameSuffixes.contains(where: { appName.hasSuffix($0) }) {
            return true
        }
        return false
    }
}

/// Race-free merger for combining slow full AX scans with instantaneous per-PID launches and exits.
public enum StatusDiscoveryMerger {
    /// Replaces entries belonging to `pid` in `existing` with `newEntries` while keeping order stable.
    public static func replaceEntries(
        in existing: [StatusEntry],
        forPID pid: Int32,
        with newEntries: [StatusEntry]
    ) -> [StatusEntry] {
        var result = existing.filter { $0.pid != pid }
        result.append(contentsOf: newEntries)
        return result
    }

    /// Removes all entries owned by any terminated PID.
    public static func removeEntries(
        in existing: [StatusEntry],
        forPIDs terminatedPIDs: Set<Int32>
    ) -> [StatusEntry] {
        guard !terminatedPIDs.isEmpty else { return existing }
        return existing.filter { !terminatedPIDs.contains($0.pid) }
    }

    /// Merges a completed full scan (`scanned`) into `current` without resurrecting dead PIDs
    /// or clobbering entries discovered incrementally after `scanStartGeneration`.
    public static func mergeFullScan(
        scanned: [StatusEntry],
        current: [StatusEntry],
        livePIDs: Set<Int32>,
        incrementalGenerations: [Int32: UInt64],
        scanStartGeneration: UInt64
    ) -> [StatusEntry] {
        var merged = scanned.filter { livePIDs.contains($0.pid) }
        let scannedPIDs = Set(merged.map(\.pid))
        for entry in current {
            guard livePIDs.contains(entry.pid),
                  !scannedPIDs.contains(entry.pid),
                  let commitGen = incrementalGenerations[entry.pid],
                  commitGen > scanStartGeneration
            else { continue }
            merged.append(entry)
        }
        return merged
    }
}

/// Pure front-to-back window classifier for deciding whether a global click outside the visible
/// Notch Island drawer landed on an associated menu/popover (keep open) or truly outside (collapse).
public struct ScreenWindowHit: Equatable, Sendable {
    public let windowNumber: Int
    public let ownerPID: Int32
    public let ownerAppBundlePath: String?
    public let ownerName: String?
    public let layer: Int
    public let width: Double
    public let height: Double
    public let alpha: Double

    public init(
        windowNumber: Int,
        ownerPID: Int32,
        ownerAppBundlePath: String? = nil,
        ownerName: String? = nil,
        layer: Int,
        width: Double,
        height: Double,
        alpha: Double = 1.0
    ) {
        self.windowNumber = windowNumber
        self.ownerPID = ownerPID
        self.ownerAppBundlePath = AppBundlePath.enclosingAppPath(ownerAppBundlePath)
        self.ownerName = ownerName
        self.layer = layer
        self.width = width
        self.height = height
        self.alpha = alpha
    }
}

public enum OutsideClickClassifier {
    /// Returns `true` when the click hit a menu or floating popover belonging to Notch Island or
    /// the last triggered status-bar item, so the drawer should remain open.
    public static func shouldKeepDrawerOpen(
        windowsUnderPoint: [ScreenWindowHit],
        ownPID: Int32,
        ignoredOwnWindowNumbers: Set<Int>,
        triggeredPID: Int32?,
        triggeredAppBundlePath: String?,
        screenWidth: Double,
        screenHeight: Double
    ) -> Bool {
        let normalizedTriggeredPath = AppBundlePath.enclosingAppPath(triggeredAppBundlePath)

        for window in windowsUnderPoint {
            guard window.alpha > 0, window.width > 0, window.height > 0 else { continue }

            // Skip Notch Island's own oversized transparent canvas (and suppressed monitor window):
            // interactive hits inside the visible drawer are already handled before this classifier.
            if window.ownerPID == ownPID && ignoredOwnWindowNumbers.contains(window.windowNumber) {
                continue
            }

            // Skip macOS Dock's full-screen transparent layer-20 overlay so floating popovers
            // underneath (e.g. NSWindow.Level.floating == 3) are still inspected accurately.
            if window.layer == 20,
               window.width >= screenWidth * 0.9,
               window.height >= screenHeight * 0.9
            {
                continue
            }

            // Any other visible Notch Island window (mirrored NSMenu, context menu, onboarding, detail popover).
            if window.ownerPID == ownPID {
                return true
            }

            // Native macOS popup / context menus (kCGPopUpMenuWindowLevel = 101) extending outside the drawer.
            if window.layer >= 100 {
                return true
            }

            // Top menu bar backdrop (Window Server layer 24) or ordinary menu bar icon strip (layer 25, <= 46pt):
            // clicking outside the drawer on the top bar counts as an outside click.
            if window.layer == 24 && window.height <= 46 {
                return false
            }
            if window.layer == 25 && window.height <= 46 {
                return false
            }

            // Floating popover / auxiliary panel belonging to the status entry just triggered from the drawer.
            let isTriggeredOwner: Bool = {
                if let triggeredPID, window.ownerPID == triggeredPID { return true }
                if let normalizedTriggeredPath,
                   let winPath = window.ownerAppBundlePath,
                   winPath == normalizedTriggeredPath
                {
                    return true
                }
                return false
            }()

            if isTriggeredOwner && window.layer > 0 {
                return true
            }

            // First real non-menu window (e.g. normal layer-0 app window or desktop) -> genuine outside click.
            return false
        }

        return false
    }
}
