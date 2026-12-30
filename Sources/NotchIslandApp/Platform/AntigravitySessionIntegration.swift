import AppKit
import ApplicationServices
import NotchIslandDomain

/// Completely decoupled Antigravity-specific session integration.
/// Uses standard macOS Accessibility (`AXUIElement`) on the Electron desktop app to:
/// 1. Resolve the real sidebar conversation title (`AXDescription`) for a given `conversationId`.
/// 2. Best-effort focus that exact conversation by pressing its sidebar `AXLink` (`/c/<conversationId>`).
///
/// Removing this file and omitting it from `main.swift` leaves all other Notch Island features unaffected.
final class AntigravitySessionIntegration: TaskSessionIntegrating {
    let source: TaskSource = .antigravity

    private static let maxCachedTitles = 64
    private var titleCache: [String: String] = [:]

    func resolveSessionTitle(for task: TaskRecord) async -> String? {
        guard task.source == .antigravity,
              let conversationID = Self.conversationID(from: task.id)
        else { return nil }

        if let cached = titleCache[conversationID] {
            return cached
        }
        guard AXIsProcessTrusted(),
              let pid = Self.runningAntigravityPID(bundleID: task.effectiveAppBundleID)
        else { return nil }

        guard let resolved = await AntigravityAXWorker.lookupTitle(pid: pid, conversationID: conversationID),
              !resolved.isEmpty
        else { return nil }

        if titleCache.count >= Self.maxCachedTitles {
            titleCache.removeAll(keepingCapacity: true)
        }
        titleCache[conversationID] = resolved
        return resolved
    }

    func focusSession(for task: TaskRecord) async -> Bool {
        guard task.source == .antigravity,
              let conversationID = Self.conversationID(from: task.id)
        else { return false }

        let bundleID = task.effectiveAppBundleID
        let wasFrontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
        guard let pid = await activateAntigravity(bundleID: bundleID) else { return false }

        if !wasFrontmost {
            try? await Task.sleep(for: .milliseconds(80))
        }
        guard !Task.isCancelled, AXIsProcessTrusted() else { return false }

        let fallbackTitle = titleCache[conversationID] ?? Self.cleanFallbackTitle(task.title)
        let focused = await AntigravityAXWorker.focusConversation(
            pid: pid,
            conversationID: conversationID,
            fallbackTitle: fallbackTitle
        )
        return focused
    }

    func activeSessionTaskIDIfFrontmost() async -> String? {
        guard AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == TaskSource.antigravity.defaultAppBundleID
        else { return nil }

        guard let conversationID = await AntigravityAXWorker.activeConversationID(pid: front.processIdentifier) else {
            return nil
        }
        return "agy:\(conversationID)"
    }

    private func activateAntigravity(bundleID: String) async -> pid_t? {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID && !$0.isTerminated }) {
            app.unhide()
            app.activate()
            return app.processIdentifier
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let launched = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return launched?.processIdentifier
        }
        return nil
    }

    private static func runningAntigravityPID(bundleID: String) -> pid_t? {
        NSWorkspace.shared.runningApplications
            .first(where: { $0.bundleIdentifier == bundleID && !$0.isTerminated })?
            .processIdentifier
    }

    private static func conversationID(from taskID: String) -> String? {
        guard taskID.hasPrefix("agy:") else { return nil }
        let raw = String(taskID.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private static func cleanFallbackTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "Antigravity 对话", !trimmed.contains(" · ") else { return nil }
        return trimmed
    }
}

private nonisolated enum AntigravityAXWorker {
    private static let maxVisitedNodes = 3_200

    @concurrent
    static func lookupTitle(pid: pid_t, conversationID: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        enableManualAccessibility(on: axApp)
        guard let match = findConversationLink(in: axApp, conversationID: conversationID, fallbackTitle: nil) else {
            return nil
        }
        return match.title
    }

    @concurrent
    static func focusConversation(pid: pid_t, conversationID: String, fallbackTitle: String?) async -> Bool {
        guard !Task.isCancelled else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        enableManualAccessibility(on: axApp)
        guard let match = findConversationLink(
            in: axApp,
            conversationID: conversationID,
            fallbackTitle: fallbackTitle
        ) else {
            return false
        }

        _ = AXUIElementPerformAction(match.window, kAXRaiseAction as CFString)
        _ = AXUIElementPerformAction(match.link, "AXScrollToVisible" as CFString)
        return AXUIElementPerformAction(match.link, kAXPressAction as CFString) == .success
    }

    @concurrent
    static func activeConversationID(pid: pid_t) async -> String? {
        guard !Task.isCancelled else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        enableManualAccessibility(on: axApp)
        guard let window = focusedOrMainWindow(of: axApp) else { return nil }

        // Top-level Electron AXWebArea appears within ~16 nodes of the window root;
        // skipping descent into AXWebArea subtrees keeps this lookup under ~3ms.
        var queue: [AXUIElement] = [window]
        var head = 0
        var visited = 0
        let maxActiveScanNodes = 120

        while head < queue.count && visited < maxActiveScanNodes {
            guard !Task.isCancelled else { return nil }
            let element = queue[head]
            head += 1
            visited += 1

            if stringAttribute(element, kAXRoleAttribute) == "AXWebArea" {
                if let urlPath = urlPathLowercased(of: element),
                   let conversationID = extractConversationID(fromPath: urlPath)
                {
                    return conversationID
                }
                continue
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement]
            {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }

    private static func focusedOrMainWindow(of axApp: AXUIElement) -> AXUIElement? {
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, attr as CFString, &ref) == .success,
               let ref,
               CFGetTypeID(ref) == AXUIElementGetTypeID()
            {
                return (ref as! AXUIElement)
            }
        }
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let windows = windowsRef as? [AXUIElement]
        {
            return windows.first
        }
        return nil
    }

    private static func extractConversationID(fromPath path: String) -> String? {
        let components = path.split(separator: "/").map(String.init)
        guard let cIndex = components.firstIndex(of: "c"),
              cIndex + 1 < components.count
        else { return nil }
        let candidate = components[cIndex + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? nil : candidate
    }

    private struct MatchedLink {
        let window: AXUIElement
        let link: AXUIElement
        let title: String?
    }

    private static func enableManualAccessibility(on axApp: AXUIElement) {
        _ = AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    private static func findConversationLink(
        in axApp: AXUIElement,
        conversationID: String,
        fallbackTitle: String?
    ) -> MatchedLink? {
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement],
              !windows.isEmpty
        else { return nil }

        let targetSuffix = "/c/\(conversationID.lowercased())"
        var titleFallbackMatch: MatchedLink?

        for window in windows {
            guard !Task.isCancelled else { return nil }
            let winFrame = frame(of: window)
            var queue: [AXUIElement] = [window]
            var head = 0
            var visited = 0

            while head < queue.count && visited < maxVisitedNodes {
                guard !Task.isCancelled else { return nil }
                let element = queue[head]
                head += 1
                visited += 1

                if stringAttribute(element, kAXRoleAttribute) == "AXLink" {
                    let desc = cleanTitle(stringAttribute(element, kAXDescriptionAttribute))
                    let titleAttr = cleanTitle(stringAttribute(element, kAXTitleAttribute))
                    let label = desc ?? titleAttr

                    if let urlPath = urlPathLowercased(of: element), urlPath.hasSuffix(targetSuffix) {
                        return MatchedLink(window: window, link: element, title: label)
                    }

                    if titleFallbackMatch == nil,
                       let fallbackTitle,
                       let label,
                       label == fallbackTitle,
                       isInSidebarRegion(element: element, windowFrame: winFrame)
                    {
                        titleFallbackMatch = MatchedLink(window: window, link: element, title: label)
                    }
                    continue
                }

                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement]
                {
                    queue.append(contentsOf: children)
                }
            }
        }

        return titleFallbackMatch
    }

    private static func urlPathLowercased(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success else {
            return nil
        }
        if let url = value as? URL {
            return url.path.lowercased()
        }
        if let str = value as? String, let url = URL(string: str) {
            return url.path.lowercased()
        }
        return nil
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private static func isInSidebarRegion(element: AXUIElement, windowFrame: CGRect?) -> Bool {
        guard let windowFrame, let rect = frame(of: element) else { return true }
        return (rect.minX - windowFrame.minX) < 380
    }

    private static func cleanTitle(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
