import AppKit

/// Native macOS `NSStatusItem` wide-spacer separator (verified on macOS 26.5.2 Tahoe):
/// - Hiding mode (`length = 10_000`): invisible spacer that pushes all menu bar icons to its left off-screen
///   so they live cleanly inside the Notch Island drawer, while icons and Live Strips to its right remain
///   100% native macOS 26 Tahoe glass with 0% color mismatch and 0 Screen Recording permission.
/// - Arrange mode (`length = 22`): shrinks to a subtle `chevron.compact.right` handle so the user can freely
///   `⌘+Drag` any icon or Live Strip (Stats, Surge, etc.) to either side of the divider.
final class MenuBarSeparatorService: NSObject, MenuBarSeparating {
    private static let autosaveName = "com.jensen.notchisland.separator"
    private static let preferredPositionKey = "NSStatusItem Preferred Position \(autosaveName)"
    private static let defaultInitialRightOffset: Double = 360.0
    private static let hidingLength: CGFloat = 10_000
    private static let arrangeLength: CGFloat = 22

    private(set) var isHidingLeftItems = true
    var onToggleArrangeMode: (@MainActor () -> Void)?
    var onRequestContextMenu: (@MainActor () -> NSMenu?)?

    private var statusItem: NSStatusItem?

    func start() {
        guard statusItem == nil else { return }

        // Seed initial position cleanly on the visible right bar only on brand-new launch;
        // once the user ⌘-drags the divider, macOS persists their chosen position automatically.
        if UserDefaults.standard.object(forKey: Self.preferredPositionKey) == nil {
            UserDefaults.standard.set(Self.defaultInitialRightOffset, forKey: Self.preferredPositionKey)
        }

        let item = NSStatusBar.system.statusItem(withLength: Self.arrangeLength)
        item.autosaveName = Self.autosaveName
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.image = nil
            button.title = ""
            button.toolTip = nil
            (button.cell as? NSButtonCell)?.highlightsBy = []
        }
        statusItem = item

        // Expand to hiding width only after macOS places the autosaved/seeded slot cleanly on the right bar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, self.statusItem != nil else { return }
            self.applyAppearance()
        }
    }

    func setHidingLeftItems(_ hiding: Bool) {
        guard isHidingLeftItems != hiding else { return }
        isHidingLeftItems = hiding
        applyAppearance()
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

    private func applyAppearance() {
        guard let item = statusItem, let button = item.button else { return }
        if isHidingLeftItems {
            item.length = Self.hidingLength
            button.image = nil
            button.title = ""
            button.toolTip = nil
            (button.cell as? NSButtonCell)?.highlightsBy = []
        } else {
            item.length = Self.arrangeLength
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            let symbol = NSImage(systemSymbolName: "chevron.compact.right", accessibilityDescription: "右栏整理分隔线")?
                .withSymbolConfiguration(config)
            symbol?.isTemplate = true
            button.image = symbol
            button.title = ""
            button.toolTip = "整理模式：按住 ⌘ 将任意图标或实时条拖到右侧保留、拖到左侧收进灵动岛；点击此处或按 ⌥⌘B 立即收起"
            (button.cell as? NSButtonCell)?.highlightsBy = .changeGrayCellMask
        }
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        let isRightClick = event.type == .rightMouseUp
            || event.type == .rightMouseDown
            || event.modifierFlags.contains(.control)
        if isRightClick {
            if let menu = onRequestContextMenu?() {
                NSMenu.popUpContextMenu(menu, with: event, for: sender)
            }
            return
        }
        // In Arrange mode, left-clicking the divider handle immediately collapses left items back into the island.
        // In Hiding mode, left-clicking empty top bar space stays silently inert (no visual flash).
        if !isHidingLeftItems {
            onToggleArrangeMode?()
        }
    }
}
