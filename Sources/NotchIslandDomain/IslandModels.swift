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

/// Pure-black liquid bubble that buds off the right edge of the physical notch
/// when a notification count or status capsule (HUD / task) is active.
public enum BuddingBubble: Equatable, Sendable {
    case hud(HUDEvent)
    case unread(UnreadSummary)
}

/// Visual contrast tone computed from the sampled right status bar wallpaper backdrop.
public enum MenuBarBackdropTone: Equatable, Sendable {
    case lightBackdropDarkInk
    case darkBackdropLightInk

    public var isDarkBackdrop: Bool {
        self == .darkBackdropLightInk
    }

    public static func fromLuminance(_ luminance: Double) -> Self {
        luminance < 0.56 ? .darkBackdropLightInk : .lightBackdropDarkInk
    }
}

/// A transparent, click-through cutout punched in the level-26 Rewritten Status Bar
/// so an underlying Layer-25 third-party Live Strip shines through at native sharpness with zero Screen Recording.
public struct RightBarCutout: Equatable, Sendable {
    public let entryID: StatusEntryID
    /// Horizontal range in RightStatusBarPanel local coordinates (`0 ... rightBarWidth`).
    public let localMinX: Double
    public let localWidth: Double

    public var localMaxX: Double { localMinX + localWidth }

    public init(entryID: StatusEntryID, localMinX: Double, localWidth: Double) {
        self.entryID = entryID
        self.localMinX = localMinX
        self.localWidth = localWidth
    }

    /// Computes valid non-overlapping cutouts for pinned visible Live Strips that fit safely
    /// between the physical notch right edge and the rewritten right-hand system cluster.
    public static func compute(
        pinnedLiveEntries: [StatusEntry],
        geometry: ActiveDisplayGeometry,
        reservedRightWidth: Double
    ) -> [Self] {
        let safeMaxLocalX = max(0, geometry.rightBarWidth - max(0, reservedRightWidth) - 6)
        guard safeMaxLocalX >= 24 else { return [] }

        var cutouts: [Self] = []
        for entry in pinnedLiveEntries {
            guard !entry.isOccludedByNotch, !entry.frame.isEmpty else { continue }
            guard entry.frame.y >= -4 && entry.frame.y < geometry.barHeight + 8 else { continue }
            let rawMinX = entry.frame.x - geometry.rightBarMinX
            let rawMaxX = rawMinX + entry.frame.width
            // Require the entire item to lie cleanly inside the open zone left of our rewritten system widgets.
            guard rawMinX >= 0, rawMaxX <= safeMaxLocalX, entry.frame.width >= 16 else { continue }
            cutouts.append(Self(entryID: entry.id, localMinX: rawMinX, localWidth: entry.frame.width))
        }
        return cutouts.sorted { $0.localMinX < $1.localMinX }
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

public enum CompactActivity: Equatable, Sendable {
    case hud(HUDEvent)
    case unread(UnreadSummary)
}

public enum SystemWidgetKind: String, CaseIterable, Equatable, Sendable {
    case inputSource
    case wifi
    case battery
    case controlCenter
    case clock
}

public struct SystemStatusSnapshot: Equatable, Sendable {
    public let inputSourceLabel: String
    public let inputSourceID: String
    public let isWiFiPoweredOn: Bool
    public let isWiFiConnected: Bool
    /// Normalized 0...3 bar count for connected Wi-Fi.
    public let wifiSignalBars: Int
    public let batteryPercentage: Int?
    public let isBatteryCharging: Bool
    public let isBatteryPluggedIn: Bool
    public let clockText: String

    public init(
        inputSourceLabel: String = "En",
        inputSourceID: String = "",
        isWiFiPoweredOn: Bool = true,
        isWiFiConnected: Bool = false,
        wifiSignalBars: Int = 3,
        batteryPercentage: Int? = nil,
        isBatteryCharging: Bool = false,
        isBatteryPluggedIn: Bool = false,
        clockText: String = ""
    ) {
        self.inputSourceLabel = inputSourceLabel
        self.inputSourceID = inputSourceID
        self.isWiFiPoweredOn = isWiFiPoweredOn
        self.isWiFiConnected = isWiFiConnected
        self.wifiSignalBars = min(max(wifiSignalBars, 0), 3)
        self.batteryPercentage = batteryPercentage
        self.isBatteryCharging = isBatteryCharging
        self.isBatteryPluggedIn = isBatteryPluggedIn
        self.clockText = clockText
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
