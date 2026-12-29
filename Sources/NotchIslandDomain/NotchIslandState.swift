import Foundation

/// Persisted user state for Notch Island covering Stable Order, Hidden List,
/// Pinned Right-Bar Items, Live Strip overrides, and behavioral toggles.
public struct NotchIslandState: Codable, Equatable, Sendable {
    public static let maxPinnedRightBarItems = 4

    public var orderedIDs: [StatusEntryID]
    public var hiddenIDs: Set<StatusEntryID>
    public var mutedBadgeIDs: Set<StatusEntryID>
    public var liveStripIDs: Set<StatusEntryID>
    public var suppressedLiveStripIDs: Set<StatusEntryID>
    /// Up to 2 third-party Status Entries pinned permanently into the Rewritten Status Bar.
    public var pinnedRightBarIDs: [StatusEntryID]
    /// Optional TopNotch-style pure-black backdrop behind the left App Menu Zone.
    public var showsLeftBezelBackdrop: Bool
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

    public init(
        orderedIDs: [StatusEntryID] = [],
        hiddenIDs: Set<StatusEntryID> = [],
        mutedBadgeIDs: Set<StatusEntryID> = [],
        liveStripIDs: Set<StatusEntryID> = [],
        suppressedLiveStripIDs: Set<StatusEntryID> = [],
        pinnedRightBarIDs: [StatusEntryID] = [],
        showsLeftBezelBackdrop: Bool = false,
        autoCaptureScreenshots: Bool = true,
        pinnedShelfPaths: [String] = [],
        isDrawerPinned: Bool = false,
        isHUDInterceptionEnabled: Bool = true,
        enabledTaskSources: Set<TaskSource> = [.terminal]
    ) {
        self.orderedIDs = orderedIDs
        self.hiddenIDs = hiddenIDs
        self.mutedBadgeIDs = mutedBadgeIDs
        self.liveStripIDs = liveStripIDs
        self.suppressedLiveStripIDs = suppressedLiveStripIDs
        self.pinnedRightBarIDs = Array(pinnedRightBarIDs.prefix(Self.maxPinnedRightBarItems))
        self.showsLeftBezelBackdrop = showsLeftBezelBackdrop
        self.autoCaptureScreenshots = autoCaptureScreenshots
        self.pinnedShelfPaths = pinnedShelfPaths
        self.isDrawerPinned = isDrawerPinned
        self.isHUDInterceptionEnabled = isHUDInterceptionEnabled
        self.enabledTaskSources = enabledTaskSources
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.orderedIDs = try c.decodeIfPresent([StatusEntryID].self, forKey: .orderedIDs) ?? []
        self.hiddenIDs = try c.decodeIfPresent(Set<StatusEntryID>.self, forKey: .hiddenIDs) ?? []
        self.mutedBadgeIDs = try c.decodeIfPresent(Set<StatusEntryID>.self, forKey: .mutedBadgeIDs) ?? []
        self.liveStripIDs = try c.decodeIfPresent(Set<StatusEntryID>.self, forKey: .liveStripIDs) ?? []
        self.suppressedLiveStripIDs = try c.decodeIfPresent(Set<StatusEntryID>.self, forKey: .suppressedLiveStripIDs) ?? []
        let rawPinned = try c.decodeIfPresent([StatusEntryID].self, forKey: .pinnedRightBarIDs) ?? []
        self.pinnedRightBarIDs = Array(rawPinned.prefix(Self.maxPinnedRightBarItems))
        self.showsLeftBezelBackdrop = try c.decodeIfPresent(Bool.self, forKey: .showsLeftBezelBackdrop) ?? false
        self.autoCaptureScreenshots = try c.decodeIfPresent(Bool.self, forKey: .autoCaptureScreenshots) ?? true
        self.pinnedShelfPaths = try c.decodeIfPresent([String].self, forKey: .pinnedShelfPaths) ?? []
        self.isDrawerPinned = try c.decodeIfPresent(Bool.self, forKey: .isDrawerPinned) ?? false
        self.isHUDInterceptionEnabled = try c.decodeIfPresent(Bool.self, forKey: .isHUDInterceptionEnabled) ?? true
        self.enabledTaskSources = try c.decodeIfPresent(Set<TaskSource>.self, forKey: .enabledTaskSources) ?? [.terminal]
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

    public func isLiveStrip(_ entry: StatusEntry) -> Bool {
        if liveStripIDs.contains(entry.id) { return true }
        if suppressedLiveStripIDs.contains(entry.id) { return false }
        return entry.isDefaultLiveStrip
    }

    public mutating func setLiveStrip(_ enabled: Bool, for entry: StatusEntry) {
        if enabled {
            suppressedLiveStripIDs.remove(entry.id)
            if !entry.isDefaultLiveStrip {
                liveStripIDs.insert(entry.id)
            }
        } else {
            liveStripIDs.remove(entry.id)
            if entry.isDefaultLiveStrip {
                suppressedLiveStripIDs.insert(entry.id)
            }
        }
    }

    public func isPinnedToRightBar(_ id: StatusEntryID) -> Bool {
        pinnedRightBarIDs.contains(id)
    }

    /// Toggles pinning of a third-party entry into the Rewritten Status Bar (FIFO capped at 2).
    public mutating func togglePinnedToRightBar(_ id: StatusEntryID) {
        if let idx = pinnedRightBarIDs.firstIndex(of: id) {
            pinnedRightBarIDs.remove(at: idx)
        } else {
            hiddenIDs.remove(id)
            if pinnedRightBarIDs.count >= Self.maxPinnedRightBarItems {
                pinnedRightBarIDs.removeFirst()
            }
            pinnedRightBarIDs.append(id)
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

    public func pinnedRightBarEntries(from visible: [StatusEntry]) -> [StatusEntry] {
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return pinnedRightBarIDs.compactMap { byID[$0] }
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
        pinnedRightBarIDs.removeAll { $0 == id }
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
