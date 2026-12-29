import AppKit
import NotchIslandDomain

enum NotchWindowLayout {
    /// Level 23: strictly below macOS native menu bar text (level 24) and above desktop wallpaper.
    static let leftBackdropLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) - 1)
    /// Level 26: above macOS native status bar items (level 25), below NSMenu (level 101).
    static let rightBarLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
    /// Level 27: above the right status bar so Compact Activity wings and Expanded Drawer never clip.
    static let islandLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)

    static let expandedWidth: CGFloat = 468
    static let settingsExpandedWidth: CGFloat = 520
    static let collapsedTopBuffer: CGFloat = 6
    static let drawerShadowSlack: CGFloat = 24

    static func activeScreen() -> NSScreen? {
        if let main = NSScreen.main {
            return main
        }
        let mouse = NSEvent.mouseLocation
        if let hovered = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return hovered
        }
        return NSScreen.screens.first
    }

    static func screen(for displayID: UInt32) -> NSScreen? {
        NSScreen.screens.first { screenID(of: $0) == displayID }
    }

    static func screenID(of screen: NSScreen) -> UInt32 {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func geometry(for screen: NSScreen) -> ActiveDisplayGeometry {
        let frame = screen.frame
        let visible = screen.visibleFrame
        let auxLeft = screen.auxiliaryTopLeftArea.map(EntryRect.init)
        let auxRight = screen.auxiliaryTopRightArea.map(EntryRect.init)
        return ActiveDisplayGeometry.compute(
            displayID: screenID(of: screen),
            screenFrame: EntryRect(frame),
            visibleFrame: EntryRect(visible),
            safeAreaTop: Double(screen.safeAreaInsets.top),
            auxiliaryTopLeft: auxLeft,
            auxiliaryTopRight: auxRight
        )
    }

    /// Detects whether a true macOS full-screen Space has hidden the native menu bar on the given display.
    static func isMenuBarHiddenForFullscreen(on displayID: UInt32) -> Bool {
        let displayBounds = CGDisplayBounds(CGDirectDisplayID(displayID))
        guard !displayBounds.isEmpty else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []

        var hasMenuBarWindowOnDisplay = false
        var hasFullscreenAppWindowOnDisplay = false
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        for window in windows {
            guard let boundsDict = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = boundsDict["X"], let y = boundsDict["Y"],
                  let w = boundsDict["Width"], let h = boundsDict["Height"],
                  w > 0, h > 0
            else { continue }
            let rect = CGRect(x: x, y: y, width: w, height: h)
            guard rect.intersects(displayBounds) else { continue }
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            if layer == 24 && y <= displayBounds.minY + 4 && h >= 18 && w >= displayBounds.width * 0.5 {
                hasMenuBarWindowOnDisplay = true
            }
            if layer == 0,
               let pid = window[kCGWindowOwnerPID as String] as? pid_t,
               pid == frontPID,
               w >= displayBounds.width - 2,
               h >= displayBounds.height - 44,
               y <= displayBounds.minY + 42
            {
                hasFullscreenAppWindowOnDisplay = true
            }
        }
        return !hasMenuBarWindowOnDisplay && hasFullscreenAppWindowOnDisplay
    }
}

extension EntryRect {
    init(_ rect: CGRect) {
        self.init(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
