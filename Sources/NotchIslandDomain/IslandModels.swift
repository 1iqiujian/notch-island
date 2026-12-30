import Foundation

/// Top-level mutually exclusive visual state of the Notch Island.
public enum IslandState: Equatable, Sendable {
    case collapsed
    case expanded(DrawerTab)

    public var isExpanded: Bool {
        if case .expanded = self { return true }
        return false
    }

    public var activeTab: DrawerTab? {
        if case .expanded(let tab) = self { return tab }
        return nil
    }
}

/// Pure-black liquid bubble(s) beneath the physical notch:
/// - `.hud`: transient 1.65s system HUD temporarily taking over the bubble slot
/// - `.notifications`: coexisting AI/terminal tasks and hidden-app unread notifications (single or stacked)
public enum BuddingBubble: Equatable, Sendable {
    case hud(HUDEvent)
    case notifications(BubbleStackSnapshot)
}

/// Per-application unread notification surfaced in the multi-bubble stack beneath the notch.
public struct UnreadAppBubbleItem: Equatable, Sendable {
    public let entryID: StatusEntryID
    public let dedupKey: String
    public let appName: String
    public let badge: NotificationBadge
    public let updatedAt: Date

    public init(
        entryID: StatusEntryID,
        dedupKey: String,
        appName: String,
        badge: NotificationBadge,
        updatedAt: Date
    ) {
        self.entryID = entryID
        self.dedupKey = dedupKey
        self.appName = appName
        self.badge = badge
        self.updatedAt = updatedAt
    }
}

/// Single coexisting notification item (either an actionable AI/terminal task or a hidden app with unread badges).
public enum BubbleNotificationItem: Identifiable, Equatable, Sendable {
    case task(TaskRecord)
    case unread(UnreadAppBubbleItem)

    public var id: String {
        switch self {
        case .task(let record): "task:\(record.id)"
        case .unread(let app): "unread:\(app.dedupKey)"
        }
    }

    /// Blocking tasks (`needsAttention` > `failed`) surface ahead of routine notifications;
    /// `completed` tasks and app `unread` badges share the same tier so the freshest event rises to the front.
    public var stackPriority: Int {
        switch self {
        case .task(let record):
            switch record.status {
            case .needsAttention: 2
            case .failed: 1
            case .completed, .running: 0
            }
        case .unread:
            0
        }
    }

    public var updatedAt: Date {
        switch self {
        case .task(let record): record.updatedAt
        case .unread(let app): app.updatedAt
        }
    }
}

/// Tracks per-app unread badge watermarks for temporarily dismissed unread bubbles.
/// Dismissing an unread bubble hides the current wave without permanently muting the app:
/// - If the unread count increases (e.g. 3 -> 4 or dot -> 1), the bubble immediately re-surfaces.
/// - If the unread count decreases (e.g. 3 -> 1), the watermark ratchets down to 1 so a later
///   new message (1 -> 2) still re-surfaces reliably.
/// - Once the app clears to `.none`, the watermark is removed completely.
public struct UnreadBubbleDismissalTracker: Equatable, Sendable {
    private var baselines: [String: NotificationBadge] = [:]

    public init() {}

    public mutating func dismiss(key: String, badge: NotificationBadge) {
        guard badge != .none else { return }
        baselines[key] = badge
    }

    @discardableResult
    public mutating func reconcile(liveBadges: [String: NotificationBadge]) -> Set<String> {
        var resurfaced: Set<String> = []
        for (key, baseline) in baselines {
            guard let live = liveBadges[key], live != .none else {
                baselines.removeValue(forKey: key)
                continue
            }
            if Self.hasIncreased(from: baseline, to: live) {
                baselines.removeValue(forKey: key)
                resurfaced.insert(key)
            } else if Self.hasDecreased(from: baseline, to: live) {
                baselines[key] = live
            }
        }
        return resurfaced
    }

    public func isDismissed(key: String, currentBadge: NotificationBadge) -> Bool {
        guard currentBadge != .none, let baseline = baselines[key] else { return false }
        return !Self.hasIncreased(from: baseline, to: currentBadge)
    }

    private static func hasIncreased(from old: NotificationBadge, to new: NotificationBadge) -> Bool {
        switch (old, new) {
        case (.none, .dot), (.none, .count): true
        case (.dot, .count(let n)): n > 0
        case (.count(let a), .count(let b)): b > a
        default: false
        }
    }

    private static func hasDecreased(from old: NotificationBadge, to new: NotificationBadge) -> Bool {
        switch (old, new) {
        case (.count(let a), .count(let b)): b < a
        case (.count, .dot): true
        default: false
        }
    }
}

/// Deterministic ordered snapshot of coexisting notification bubbles (front item at index 0,
/// up to `maxVisible` expanded pills, and any overflow items folded into a trailing `+N` pill).
public struct BubbleStackSnapshot: Equatable, Sendable {
    public static let defaultMaxVisible = 4

    public let items: [BubbleNotificationItem]
    public let visibleItems: [BubbleNotificationItem]
    public let overflowItems: [BubbleNotificationItem]

    public var isEmpty: Bool { items.isEmpty }
    public var isStackable: Bool { items.count > 1 }
    public var hiddenStackCount: Int { max(0, items.count - 1) }

    public init(items: [BubbleNotificationItem], maxVisible: Int = defaultMaxVisible) {
        let sorted = items.sorted { lhs, rhs in
            if lhs.stackPriority != rhs.stackPriority {
                return lhs.stackPriority > rhs.stackPriority
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id < rhs.id
        }
        self.items = sorted
        let cap = max(1, maxVisible)
        if sorted.count <= cap {
            self.visibleItems = sorted
            self.overflowItems = []
        } else {
            self.visibleItems = Array(sorted.prefix(cap))
            self.overflowItems = Array(sorted.dropFirst(cap))
        }
    }
}

public enum DrawerTab: String, CaseIterable, Identifiable, Equatable, Sendable {
    case tray
    case shelf
    case tasks

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .tray: "托盘"
        case .shelf: "暂存架"
        case .tasks: "任务"
        }
    }

    public var symbolName: String {
        switch self {
        case .tray: "square.grid.2x2"
        case .shelf: "tray.and.arrow.down"
        case .tasks: "sparkles"
        }
    }
}

public enum HUDMetricKind: String, Equatable, Sendable {
    case volume
    case brightness
    case keyboardBacklight
}

public struct HUDEvent: Equatable, Sendable {
    public let kind: HUDMetricKind
    /// Normalized 0.0 ... 1.0 value.
    public let value: Double
    public let isMuted: Bool
    public let timestamp: Date

    public init(kind: HUDMetricKind, value: Double, isMuted: Bool = false, timestamp: Date = Date()) {
        self.kind = kind
        self.value = min(max(value, 0), 1)
        self.isMuted = isMuted
        self.timestamp = timestamp
    }

    public var symbolName: String {
        switch kind {
        case .volume:
            if isMuted || value <= 0.001 { return "speaker.slash.fill" }
            if value < 0.34 { return "speaker.wave.1.fill" }
            if value < 0.68 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return value < 0.45 ? "sun.min.fill" : "sun.max.fill"
        case .keyboardBacklight:
            return value <= 0.001 ? "light.min" : "light.max"
        }
    }

    public var percentageText: String {
        if kind == .volume && isMuted { return "静音" }
        return "\(Int((value * 100).rounded()))%"
    }
}

public struct UnreadSummary: Equatable, Sendable {
    public let totalBadge: NotificationBadge
    public let leadEntryID: StatusEntryID?
    public let leadAppName: String
    public let unreadAppCount: Int

    public init(
        totalBadge: NotificationBadge,
        leadEntryID: StatusEntryID?,
        leadAppName: String,
        unreadAppCount: Int
    ) {
        self.totalBadge = totalBadge
        self.leadEntryID = leadEntryID
        self.leadAppName = leadAppName
        self.unreadAppCount = unreadAppCount
    }
}

public enum ShelfItemOrigin: String, Codable, Equatable, Sendable {
    case droppedFile
    case autoScreenshot
    case ephemeralImage
}

public struct ShelfItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileURL: URL
    public let displayName: String
    public let origin: ShelfItemOrigin
    public let addedAt: Date
    public var isPinned: Bool
    public let isEphemeralCache: Bool

    public init(
        fileURL: URL,
        displayName: String? = nil,
        origin: ShelfItemOrigin,
        addedAt: Date = Date(),
        isPinned: Bool = false,
        isEphemeralCache: Bool = false
    ) {
        let standardized = fileURL.standardizedFileURL
        self.id = standardized.path
        self.fileURL = standardized
        self.displayName = displayName ?? standardized.lastPathComponent
        self.origin = origin
        self.addedAt = addedAt
        self.isPinned = isPinned
        self.isEphemeralCache = isEphemeralCache
    }
}

/// Pure geometric layout of the Active Display's top bar and physical (or simulated) notch in AppKit coordinates.
public struct ActiveDisplayGeometry: Equatable, Sendable {
    public static let simulatedNotchWidth: Double = 168
    public static let fallbackExternalBarHeight: Double = 28

    public let displayID: UInt32
    public let screenFrame: EntryRect
    public let visibleFrame: EntryRect
    public let hasPhysicalNotch: Bool
    public let barHeight: Double
    public let notchMinX: Double
    public let notchMaxX: Double

    public var notchWidth: Double { max(0, notchMaxX - notchMinX) }
    public var notchMidX: Double { (notchMinX + notchMaxX) / 2 }
    public var barMinY: Double { screenFrame.y + screenFrame.height - barHeight }
    public var rightBarMinX: Double { notchMaxX }
    public var rightBarWidth: Double { max(0, screenFrame.x + screenFrame.width - rightBarMinX) }
    public var leftBarWidth: Double { max(0, notchMinX - screenFrame.x) }

    public init(
        displayID: UInt32,
        screenFrame: EntryRect,
        visibleFrame: EntryRect,
        hasPhysicalNotch: Bool,
        barHeight: Double,
        notchMinX: Double,
        notchMaxX: Double
    ) {
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.visibleFrame = visibleFrame
        self.hasPhysicalNotch = hasPhysicalNotch
        self.barHeight = barHeight
        self.notchMinX = notchMinX
        self.notchMaxX = notchMaxX
    }

    public static func compute(
        displayID: UInt32,
        screenFrame: EntryRect,
        visibleFrame: EntryRect,
        safeAreaTop: Double,
        auxiliaryTopLeft: EntryRect?,
        auxiliaryTopRight: EntryRect?
    ) -> Self {
        let visibleTopGap = max(0, (screenFrame.y + screenFrame.height) - (visibleFrame.y + visibleFrame.height))
        if let left = auxiliaryTopLeft,
           let right = auxiliaryTopRight,
           left.x + left.width < right.x,
           safeAreaTop > 0
        {
            let auxBarHeight = max(left.height, right.height)
            // Cover both the safe area and the 1pt separator below the native menu bar seamlessly.
            let barHeight = max(safeAreaTop, auxBarHeight, visibleTopGap)
            return Self(
                displayID: displayID,
                screenFrame: screenFrame,
                visibleFrame: visibleFrame,
                hasPhysicalNotch: true,
                barHeight: barHeight,
                notchMinX: left.x + left.width,
                notchMaxX: right.x
            )
        }

        // External non-notched monitor: simulated top-center black pill matching real menu bar height.
        let barHeight = visibleTopGap >= 20 ? visibleTopGap : Self.fallbackExternalBarHeight
        let midX = screenFrame.x + screenFrame.width / 2
        let halfPill = min(Self.simulatedNotchWidth / 2, screenFrame.width * 0.14)
        return Self(
            displayID: displayID,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            hasPhysicalNotch: false,
            barHeight: barHeight,
            notchMinX: midX - halfPill,
            notchMaxX: midX + halfPill
        )
    }
}
