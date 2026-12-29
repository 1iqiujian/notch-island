import NotchIslandDomain
import Foundation

/// Ultra-lightweight unread notification badge reader backed by CoreServices LaunchServices `StatusLabel`.
/// Resolves nested helpers (such as Feishu's `Lark Helper.app`) to their enclosing `.app` bundle path
/// so host application badges attach accurately without touching Dock AX IPC.
final class NotificationBadgeService: NotificationBadgeReading {
    func readBadges(for entries: [StatusEntry]) async -> [StatusEntryID: NotificationBadge] {
        guard !entries.isEmpty else { return [:] }
        return await LaunchServicesBadgeWorker.readBadges(for: entries)
    }
}

private nonisolated enum LaunchServicesBadgeWorker {
    private typealias CopyRunningFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyInfoFn = @convention(c) (Int32, CFTypeRef, CFArray?) -> Unmanaged<CFDictionary>?

    private struct Symbols: @unchecked Sendable {
        let copyRunning: CopyRunningFn
        let copyInfo: CopyInfoFn

        static let shared: Symbols? = {
            guard let handle = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY),
                  let runningSym = dlsym(handle, "_LSCopyRunningApplicationArray"),
                  let infoSym = dlsym(handle, "_LSCopyApplicationInformation")
            else { return nil }
            return Symbols(
                copyRunning: unsafeBitCast(runningSym, to: CopyRunningFn.self),
                copyInfo: unsafeBitCast(infoSym, to: CopyInfoFn.self)
            )
        }()
    }

    @concurrent
    static func readBadges(for entries: [StatusEntry]) async -> [StatusEntryID: NotificationBadge] {
        let targetPaths = Set(entries.compactMap(\.appBundlePath))
        let targetBundleIDs = Set(entries.compactMap(\.bundleIdentifier).filter { !$0.isEmpty })
        guard !Task.isCancelled, !targetPaths.isEmpty || !targetBundleIDs.isEmpty,
              let symbols = Symbols.shared else { return [:] }
        let keys = ["LSBundlePath", "CFBundleIdentifier", "StatusLabel"] as CFArray
        guard let asns = symbols.copyRunning(-2)?.takeRetainedValue() as? [AnyObject] else { return [:] }

        var byAppPath: [String: NotificationBadge] = [:]
        var byBundleID: [String: NotificationBadge] = [:]

        for asn in asns {
            guard !Task.isCancelled else { return [:] }
            guard let info = symbols.copyInfo(-2, asn, keys)?.takeRetainedValue() as? [String: Any],
                  let statusDict = info["StatusLabel"] as? [String: Any],
                  let rawLabel = statusDict["label"] as? String
            else { continue }
            let path = AppBundlePath.enclosingAppPath(info["LSBundlePath"] as? String)
                .flatMap { targetPaths.contains($0) ? $0 : nil }
            let bundleID = (info["CFBundleIdentifier"] as? String)
                .flatMap { targetBundleIDs.contains($0) ? $0 : nil }
            guard path != nil || bundleID != nil else { continue }
            let badge = NotificationBadge.parse(rawLabel)
            guard badge != .none else { continue }

            if let path {
                byAppPath[path] = merge(byAppPath[path], badge)
            }
            if let bundleID {
                byBundleID[bundleID] = merge(byBundleID[bundleID], badge)
            }
        }

        var result: [StatusEntryID: NotificationBadge] = [:]
        for entry in entries {
            let matched: NotificationBadge?
            if let appPath = entry.appBundlePath, let found = byAppPath[appPath] {
                matched = found
            } else if let bundleID = entry.bundleIdentifier, let found = byBundleID[bundleID] {
                matched = found
            } else {
                matched = nil
            }
            if let matched, matched != .none {
                result[entry.id] = matched
            }
        }
        return result
    }

    private static func merge(_ existing: NotificationBadge?, _ incoming: NotificationBadge) -> NotificationBadge {
        guard let existing else { return incoming }
        switch (existing, incoming) {
        case (.count(let a), .count(let b)): return .count(max(a, b))
        case (.count, _): return existing
        case (_, .count): return incoming
        case (.dot, _), (_, .dot): return .dot
        default: return .none
        }
    }
}
