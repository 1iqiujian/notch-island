import Foundation

/// Persists tray order, hidden and muted items, shelf pins, and user preferences.
public struct NotchIslandState: Codable, Equatable, Sendable {
    public var orderedIDs: [StatusEntryID]
    public var hiddenIDs: Set<StatusEntryID>
    public var mutedBadgeIDs: Set<StatusEntryID>
    /// Automatically capture freshly created macOS screenshots into the File Shelf.
    public var autoCaptureScreenshots: Bool
    /// File paths explicitly pinned inside the File Shelf so they survive app restarts.
    public var pinnedShelfPaths: [String]
    /// Keep the Expanded Drawer open when clicking outside.
    public var isDrawerPinned: Bool
    /// Enable CGEventTap HUD interception for volume, built-in brightness, and keyboard backlight.
    public var isHUDInterceptionEnabled: Bool
    /// Opt-in AI/terminal task sources allowed to surface in Notch Island (`antigravity` & `codex` default off until enabled in settings).
    public var enabledTaskSources: Set<TaskSource>
    /// Placement of the built-in real-time system monitor obsidian capsule (`.off`, `.leftOfNotch`, `.rightOfNotch`).
    public var systemMonitorPlacement: SystemMonitorPlacement
    /// Enabled real-time metrics displayed inside the system monitor capsule.
    public var enabledSystemMonitorMetrics: Set<SystemMonitorMetric>

    public init(
        orderedIDs: [StatusEntryID] = [],
        hiddenIDs: Set<StatusEntryID> = [],
        mutedBadgeIDs: Set<StatusEntryID> = [],
        autoCaptureScreenshots: Bool = true,
        pinnedShelfPaths: [String] = [],
        isDrawerPinned: Bool = false,
        isHUDInterceptionEnabled: Bool = true,
        enabledTaskSources: Set<TaskSource> = [.terminal],
        systemMonitorPlacement: SystemMonitorPlacement = .leftOfNotch,
        enabledSystemMonitorMetrics: Set<SystemMonitorMetric> = SystemMonitorMetric.defaultEnabled
    ) {
        self.orderedIDs = orderedIDs
        self.hiddenIDs = hiddenIDs
        self.mutedBadgeIDs = mutedBadgeIDs
        self.autoCaptureScreenshots = autoCaptureScreenshots
        self.pinnedShelfPaths = pinnedShelfPaths
        self.isDrawerPinned = isDrawerPinned
        self.isHUDInterceptionEnabled = isHUDInterceptionEnabled
        self.enabledTaskSources = enabledTaskSources
        self.systemMonitorPlacement = systemMonitorPlacement
        self.enabledSystemMonitorMetrics = enabledSystemMonitorMetrics
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.orderedIDs = try c.decodeIfPresent([StatusEntryID].self, forKey: .orderedIDs) ?? []
        self.hiddenIDs = try c.decodeIfPresent(Set<StatusEntryID>.self, forKey: .hiddenIDs) ?? []
        self.mutedBadgeIDs = try c.decodeIfPresent(Set<StatusEntryID>.self, forKey: .mutedBadgeIDs) ?? []
        self.autoCaptureScreenshots = try c.decodeIfPresent(Bool.self, forKey: .autoCaptureScreenshots) ?? true
        self.pinnedShelfPaths = try c.decodeIfPresent([String].self, forKey: .pinnedShelfPaths) ?? []
        self.isDrawerPinned = try c.decodeIfPresent(Bool.self, forKey: .isDrawerPinned) ?? false
        self.isHUDInterceptionEnabled = try c.decodeIfPresent(Bool.self, forKey: .isHUDInterceptionEnabled) ?? true
        self.enabledTaskSources = try c.decodeIfPresent(Set<TaskSource>.self, forKey: .enabledTaskSources) ?? [.terminal]
        self.systemMonitorPlacement = try c.decodeIfPresent(SystemMonitorPlacement.self, forKey: .systemMonitorPlacement) ?? .leftOfNotch
        self.enabledSystemMonitorMetrics = try c.decodeIfPresent(Set<SystemMonitorMetric>.self, forKey: .enabledSystemMonitorMetrics) ?? SystemMonitorMetric.defaultEnabled
    }

    public mutating func toggleSystemMonitorMetric(_ metric: SystemMonitorMetric) {
        if enabledSystemMonitorMetrics.contains(metric) {
            // Keep at least one metric active while the capsule is enabled.
            guard enabledSystemMonitorMetrics.count > 1 else { return }
            enabledSystemMonitorMetrics.remove(metric)
        } else {
            enabledSystemMonitorMetrics.insert(metric)
        }
    }

    public func isTaskSourceEnabled(_ source: TaskSource) -> Bool {
        enabledTaskSources.contains(source)
    }

    public mutating func setTaskSourceEnabled(_ enabled: Bool, for source: TaskSource) {
        if enabled {
            enabledTaskSources.insert(source)
        } else {
            enabledTaskSources.remove(source)
        }
    }

    public func isBadgeMuted(_ id: StatusEntryID) -> Bool {
        mutedBadgeIDs.contains(id)
    }

    public mutating func setBadgeMuted(_ muted: Bool, for id: StatusEntryID) {
        if muted {
            mutedBadgeIDs.insert(id)
        } else {
            mutedBadgeIDs.remove(id)
        }
    }

    /// Appends newly discovered third-party entries at the tail of `orderedIDs` while preserving
    /// historical slot memory across exits and restarts, returning visible non-system entries.
    public mutating func reconcile(discovered: [StatusEntry]) -> [StatusEntry] {
        var activeByID: [StatusEntryID: StatusEntry] = [:]
        activeByID.reserveCapacity(discovered.count)
        for entry in discovered where !entry.isSystemItem {
            activeByID[entry.id] = entry
        }

        let knownSet = Set(orderedIDs)
        let newlyDiscovered = activeByID.values
            .filter { !knownSet.contains($0.id) }
            .sorted { lhs, rhs in
                let nameCmp = lhs.appName.localizedStandardCompare(rhs.appName)
                if nameCmp != .orderedSame {
                    return nameCmp == .orderedAscending
                }
                return lhs.id < rhs.id
            }

        for entry in newlyDiscovered {
            orderedIDs.append(entry.id)
        }

        return orderedIDs.compactMap { id in
            guard let entry = activeByID[id] else { return nil }
            guard !hiddenIDs.contains(id) else { return nil }
            return entry
        }
    }

    public mutating func moveEntry(fromID sourceID: StatusEntryID, toID destinationID: StatusEntryID) {
        guard sourceID != destinationID,
              let fromIndex = orderedIDs.firstIndex(of: sourceID),
              let toIndex = orderedIDs.firstIndex(of: destinationID)
        else {
            return
        }
        let moved = orderedIDs.remove(at: fromIndex)
        orderedIDs.insert(moved, at: toIndex)
    }

    public mutating func hide(_ id: StatusEntryID) {
        hiddenIDs.insert(id)
    }

    public mutating func unhide(_ id: StatusEntryID) {
        hiddenIDs.remove(id)
    }

    public mutating func unhideAll() {
        hiddenIDs.removeAll()
    }

    public mutating func setShelfPathPinned(_ pinned: Bool, path: String) {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if pinned {
            if !pinnedShelfPaths.contains(normalized) {
                pinnedShelfPaths.append(normalized)
            }
        } else {
            pinnedShelfPaths.removeAll { $0 == normalized }
        }
    }
}
