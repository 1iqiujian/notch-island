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
    public let children: [MirroredMenuNode]

    public init(
        path: [Int],
        title: String,
        isSeparator: Bool,
        isEnabled: Bool,
        markChar: String = "",
        children: [MirroredMenuNode] = []
    ) {
        self.id = path.map(String.init).joined(separator: ".")
        self.path = path
        self.title = title
        self.isSeparator = isSeparator
        self.isEnabled = isEnabled
        self.markChar = markChar
        self.children = children
    }
}

public struct StatusEntry: Identifiable, Equatable, Sendable {
    public static let liveStripWidthThreshold: Double = 60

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

    public var isDefaultLiveStrip: Bool {
        !isSystemItem && frame.width >= Self.liveStripWidthThreshold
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
