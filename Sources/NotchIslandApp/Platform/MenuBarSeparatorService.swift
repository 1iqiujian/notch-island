import AppKit

/// Invisible menu bar spacer that pushes items on its left off-screen.
/// It narrows briefly to let hidden items open their native popovers.
final class MenuBarSeparatorService: NSObject, MenuBarSeparating {
    private static let autosaveName = "com.jensen.notchisland.separator"
    private static let preferredPositionKey = "NSStatusItem Preferred Position \(autosaveName)"
    private static let defaultInitialRightOffset: Double = 360.0
    private static let hidingLength: CGFloat = 10_000
    private static let revealLength: CGFloat = 2

    private var isHidingLeftItems = true
    var onRequestContextMenu: (@MainActor () -> NSMenu?)?

    private var statusItem: NSStatusItem?

    func start(onPositioned: @escaping @MainActor () -> Void) {
        guard statusItem == nil else { return }

        // Let macOS restore the existing position, or seed one on first launch.
        if UserDefaults.standard.object(forKey: Self.preferredPositionKey) == nil {
            UserDefaults.standard.set(Self.defaultInitialRightOffset, forKey: Self.preferredPositionKey)
        }

        let item = NSStatusBar.system.statusItem(withLength: 22)
        item.autosaveName = Self.autosaveName
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.image = nil
            button.title = ""
            (button.cell as? NSButtonCell)?.highlightsBy = []
        }
        statusItem = item

        // Expand to hiding width only after macOS places the autosaved/seeded slot cleanly on the right bar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self, weak item] in
            guard let self, let item, self.statusItem === item else { return }
            self.updateLength()
            onPositioned()
        }
    }

    func setHidingLeftItems(_ hiding: Bool) {
        guard isHidingLeftItems != hiding else { return }
        isHidingLeftItems = hiding
        updateLength()
    }

    func currentSeparatorFrame() -> CGRect? {
        if let windowFrame = statusItem?.button?.window?.frame, !windowFrame.isEmpty {
            let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
            return CGRect(
                x: windowFrame.minX,
                y: primaryHeight - windowFrame.maxY,
                width: windowFrame.width,
                height: windowFrame.height
            )
        }
        // Fallback when macOS 26 ControlCenter hosts an off-screen wide separator window.
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in windows {
            guard (w[kCGWindowLayer as String] as? Int) == 25,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  width > 1000, y < 60
            else { continue }
            return CGRect(x: x, y: y, width: width, height: height)
        }
        return nil
    }

    func stop() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    isolated deinit {
        stop()
    }

    private func updateLength() {
        statusItem?.length = isHidingLeftItems ? Self.hidingLength : Self.revealLength
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        let isRightClick = event.type == .rightMouseUp
            || event.type == .rightMouseDown
            || event.modifierFlags.contains(.control)
        guard isRightClick, let menu = onRequestContextMenu?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: sender)
    }
}
