import Foundation

/// Configurable placement of the built-in macOS real-time system monitor capsule.
public enum SystemMonitorPlacement: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case off
    case leftOfNotch
    case rightOfNotch

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: "关闭"
        case .leftOfNotch: "刘海左侧"
        case .rightOfNotch: "刘海右侧"
        }
    }

    public var shortTitle: String {
        switch self {
        case .off: "关闭"
        case .leftOfNotch: "左侧"
        case .rightOfNotch: "右侧"
        }
    }

    public var isEnabled: Bool {
        self != .off
    }
}

/// Toggleable real-time system metrics shown inside the Style A1 dual-line obsidian capsule.
public enum SystemMonitorMetric: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case cpu
    case temperature
    case memory
    case disk
    case network

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .cpu: "CPU"
        case .temperature: "温度"
        case .memory: "内存"
        case .disk: "磁盘"
        case .network: "网速"
        }
    }

    public static let defaultEnabled: Set<SystemMonitorMetric> = [
        .cpu, .temperature, .memory, .disk, .network
    ]
}

/// Calm-until-hot semantic heat level driving subtle amber/coral emphasis only under real load.
public enum MetricHeatLevel: Int, Comparable, Equatable, Sendable {
    case calm = 0
    case warm = 1
    case critical = 2

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Immutable telemetry sample produced off the main thread by `SystemMonitorService`.
public struct SystemMonitorSnapshot: Equatable, Sendable {
    public static let maxHistorySamples = 14

    public let cpuPercent: Double
    public let temperatureCelsius: Double?
    public let memoryPercent: Double
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let diskPercent: Double
    public let diskAvailableBytes: UInt64
    public let diskTotalBytes: UInt64
    public let networkDownBytesPerSec: Double
    public let networkUpBytesPerSec: Double
    public let cpuHistory: [Double]

    public init(
        cpuPercent: Double = 0,
        temperatureCelsius: Double? = nil,
        memoryPercent: Double = 0,
        memoryUsedBytes: UInt64 = 0,
        memoryTotalBytes: UInt64 = 0,
        diskPercent: Double = 0,
        diskAvailableBytes: UInt64 = 0,
        diskTotalBytes: UInt64 = 0,
        networkDownBytesPerSec: Double = 0,
        networkUpBytesPerSec: Double = 0,
        cpuHistory: [Double] = []
    ) {
        self.cpuPercent = min(max(cpuPercent, 0), 100)
        self.temperatureCelsius = temperatureCelsius
        self.memoryPercent = min(max(memoryPercent, 0), 100)
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.diskPercent = min(max(diskPercent, 0), 100)
        self.diskAvailableBytes = diskAvailableBytes
        self.diskTotalBytes = diskTotalBytes
        self.networkDownBytesPerSec = max(0, networkDownBytesPerSec)
        self.networkUpBytesPerSec = max(0, networkUpBytesPerSec)
        self.cpuHistory = Array(cpuHistory.suffix(Self.maxHistorySamples))
    }

    public var cpuHeat: MetricHeatLevel {
        if cpuPercent >= 90 { return .critical }
        if cpuPercent >= 75 { return .warm }
        return .calm
    }

    public var temperatureHeat: MetricHeatLevel {
        guard let temp = temperatureCelsius else { return .calm }
        if temp >= 90 { return .critical }
        if temp >= 75 { return .warm }
        return .calm
    }

    public var memoryHeat: MetricHeatLevel {
        if memoryPercent >= 90 { return .critical }
        if memoryPercent >= 75 { return .warm }
        return .calm
    }

    public var diskHeat: MetricHeatLevel {
        if diskPercent >= 90 { return .critical }
        if diskPercent >= 80 { return .warm }
        return .calm
    }

    /// Maps a 0...100 percentage into a fine-grained color step:
    /// - `0`: 0..<50% (calm cool white)
    /// - `1...8`: 50..<90% in 5% increments (yellow-green → gold → amber → deep orange)
    /// - `9`: 90..<95% (coral red — red zone starts strictly at 90%)
    /// - `10`: 95...100% (crimson alert red)
    public static func percentColorStep(for percent: Double) -> Int {
        let clamped = min(max(percent, 0), 100)
        guard clamped >= 50 else { return 0 }
        return min(10, Int(floor((clamped - 50.0) / 5.0)) + 1)
    }

    /// Maps Apple Silicon chip temperature onto the same 0...10 step scale:
    /// `< 55°C` stays calm white; `55°C..<90°C` progresses smoothly; `>= 90°C` enters the red zone.
    public static func temperatureColorStep(for celsius: Double) -> Int {
        guard celsius >= 55 else { return 0 }
        let equivalentPercent = 50.0 + (celsius - 55.0) * (40.0 / 35.0)
        return percentColorStep(for: equivalentPercent)
    }

    public func overallHeat(enabledMetrics: Set<SystemMonitorMetric>) -> MetricHeatLevel {
        var highest: MetricHeatLevel = .calm
        if enabledMetrics.contains(.cpu) { highest = max(highest, cpuHeat) }
        if enabledMetrics.contains(.temperature) { highest = max(highest, temperatureHeat) }
        if enabledMetrics.contains(.memory) { highest = max(highest, memoryHeat) }
        if enabledMetrics.contains(.disk) { highest = max(highest, diskHeat) }
        return highest
    }

    public var formattedMemoryGiB: String {
        let gib = Double(1024 * 1024 * 1024)
        let used = Double(memoryUsedBytes) / gib
        let total = Double(memoryTotalBytes) / gib
        return String(format: "%.1f / %.0f GB", used, total)
    }

    public var formattedDiskAvailableGB: String {
        let gb = 1_000_000_000.0
        let avail = Double(diskAvailableBytes) / gb
        let total = Double(diskTotalBytes) / gb
        return String(format: "可用 %.0f GB / %.0f GB", avail, total)
    }

    /// Compact fixed-character network rate formatter (`0K`, `420K`, `2.4M`, `34M`, `1.2G`)
    /// so monospaced columns never jitter horizontally.
    public static func formatCompactRate(_ bytesPerSec: Double) -> String {
        let clamped = max(0, bytesPerSec)
        let kb = clamped / 1_000.0
        if kb < 1.0 {
            return "0K"
        }
        if kb < 1_000.0 {
            return "\(Int(kb.rounded()))K"
        }
        let mb = kb / 1_000.0
        if mb < 10.0 {
            return String(format: "%.1fM", mb)
        }
        if mb < 1_000.0 {
            return "\(Int(mb.rounded()))M"
        }
        let gb = mb / 1_000.0
        return String(format: "%.1fG", gb)
    }
}

/// Evaluates whether the system monitor capsule fits cleanly in a target menu-bar zone beside the notch.
public struct SystemMonitorSpaceStatus: Equatable, Sendable {
    public let placement: SystemMonitorPlacement
    public let availableWidth: Int
    public let requiredWidth: Int

    public init(placement: SystemMonitorPlacement, availableWidth: Int, requiredWidth: Int) {
        self.placement = placement
        self.availableWidth = availableWidth
        self.requiredWidth = requiredWidth
    }

    public var fits: Bool {
        placement == .off || availableWidth >= requiredWidth
    }

    public var refusalMessage: String {
        let avail = max(0, availableWidth)
        switch placement {
        case .rightOfNotch:
            return "刘海右侧空间不足（可用 \(avail)pt / 需 \(requiredWidth)pt），请先收起部分右栏图标或减少指标"
        case .leftOfNotch:
            return "刘海左侧空间不足（可用 \(avail)pt / 需 \(requiredWidth)pt），当前前台菜单较长或可减少指标"
        case .off:
            return ""
        }
    }

    public var compactSuppressedMessage: String {
        let avail = max(0, availableWidth)
        switch placement {
        case .rightOfNotch:
            return "右侧空间不足（可用 \(avail)pt / 需 \(requiredWidth)pt），胶囊已暂隐"
        case .leftOfNotch:
            return "左侧菜单较长（可用 \(avail)pt / 需 \(requiredWidth)pt），胶囊已暂隐"
        case .off:
            return ""
        }
    }

    public static func evaluate(
        placement: SystemMonitorPlacement,
        screenMinX: Double,
        screenMaxX: Double,
        notchMinX: Double,
        notchMaxX: Double,
        capsuleWidth: Double,
        leftOccupiedRightEdge: Double?,
        rightOccupiedLeftEdge: Double?,
        notchGap: Double = 8,
        edgeClearance: Double = 8
    ) -> SystemMonitorSpaceStatus {
        let required = Int(ceil(capsuleWidth))
        switch placement {
        case .off:
            return SystemMonitorSpaceStatus(placement: .off, availableWidth: required, requiredWidth: 0)
        case .leftOfNotch:
            let leftBound = max(screenMinX + edgeClearance, (leftOccupiedRightEdge ?? screenMinX) + edgeClearance)
            let avail = Int(floor((notchMinX - notchGap) - leftBound))
            return SystemMonitorSpaceStatus(placement: .leftOfNotch, availableWidth: avail, requiredWidth: required)
        case .rightOfNotch:
            let rightBound = min(screenMaxX - edgeClearance, (rightOccupiedLeftEdge ?? screenMaxX) - edgeClearance)
            let avail = Int(floor(rightBound - (notchMaxX + notchGap)))
            return SystemMonitorSpaceStatus(placement: .rightOfNotch, availableWidth: avail, requiredWidth: required)
        }
    }
}
