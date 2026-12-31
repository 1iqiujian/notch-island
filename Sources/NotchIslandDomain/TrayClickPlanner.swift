import Foundation

/// Identifies a specific `(entry, mouseButton)` combination for session-scoped menu learning.
/// Keeps left-click and right-click strictly separate (e.g. Amphetamine left-click = menu,
/// right-click = toggle action).
public struct TrayClickButtonKey: Hashable, Sendable {
    public let entryID: StatusEntryID
    public let rightClick: Bool

    public init(entryID: StatusEntryID, rightClick: Bool) {
        self.entryID = entryID
        self.rightClick = rightClick
    }
}

/// Routing decision for clicking a status item inside Notch Island (Zero-Teleport Architecture +
/// Surgical Locked-Popover Fallback):
/// - Native right-bar items ALWAYS receive direct clicks in place (0 flicker).
/// - Mounted hidden items default to zero-teleport off-screen delivery (0.0px cursor movement,
///   0 top-bar flicker, 0 icon vanishing):
///   - If an app was empirically detected this session to have a WindowServer-locked off-screen
///     popup (e.g. SwiftUI `MenuBarExtra(.window)` like WonderBox whose layer-101 window refuses
///     `AXPosition` movement), fast-path directly to the optimized single-icon reveal.
///   - If a specific `(entryID, rightClick)` pair was already observed to open that app's static
///     `AXMenu`, open the mirrored menu in-place immediately (4–16ms).
///   - Otherwise, send a zero-cursor-move off-screen event straight to ControlCenter's Mach port
///     (`LeftClick` for left-click, macOS secondary `Control+LeftClick` for right-click).
/// - Hard-unmounted off-bar items (macOS 26 `y = 981`) fall back gracefully to mirrored menu / `AXPress`.
public enum TrayClickStrategy: Equatable, Sendable {
    case nativeDirectClick(rightClick: Bool)
    case learnedMirroredMenuInPlace(rightClick: Bool)
    case lockedPopoverTemporaryReveal(rightClick: Bool)
    case offscreenDirectClick(rightClick: Bool)
    case offBarFallback(allowAXPress: Bool)
}

public enum TrayClickPlanner {
    public static func plan(
        isVisibleOnNativeRightBar: Bool,
        isMountedOnMenuBar: Bool,
        hasNativeMenu: Bool,
        isLearnedStaticMenuButton: Bool,
        isLearnedLockedPopover: Bool = false,
        rightClick: Bool
    ) -> TrayClickStrategy {
        if isVisibleOnNativeRightBar {
            return .nativeDirectClick(rightClick: rightClick)
        }
        if isMountedOnMenuBar {
            if isLearnedLockedPopover {
                return .lockedPopoverTemporaryReveal(rightClick: rightClick)
            }
            if hasNativeMenu && isLearnedStaticMenuButton {
                return .learnedMirroredMenuInPlace(rightClick: rightClick)
            }
            return .offscreenDirectClick(rightClick: rightClick)
        }
        return .offBarFallback(allowAXPress: !rightClick)
    }
}

/// Computes the clamped top-left Quartz origin so a third-party `AXPopover` or floating `AXWindow`
/// hangs directly beneath Notch Island, horizontally centered under the clicked icon.
public struct PopoverAnchorTarget: Equatable, Sendable {
    public let anchorCenterX: Double
    public let preferredTopY: Double
    public let displayMinX: Double
    public let displayMinY: Double
    public let displayWidth: Double
    public let displayHeight: Double

    public init(
        anchorCenterX: Double,
        preferredTopY: Double,
        displayMinX: Double,
        displayMinY: Double,
        displayWidth: Double,
        displayHeight: Double
    ) {
        self.anchorCenterX = anchorCenterX
        self.preferredTopY = preferredTopY
        self.displayMinX = displayMinX
        self.displayMinY = displayMinY
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
    }

    public func targetOrigin(forPopoverWidth width: Double, height: Double, margin: Double = 12) -> (x: Double, y: Double) {
        let minX = displayMinX + margin
        let maxX = max(minX, displayMinX + displayWidth - width - margin)
        let clampedX = min(max(anchorCenterX - width * 0.5, minX), maxX)

        let minY = displayMinY + 34
        let maxY = max(minY, displayMinY + displayHeight - height - margin)
        let clampedY = min(max(preferredTopY, minY), maxY)
        return (clampedX.rounded(), clampedY.rounded())
    }
}

/// Decides when a captured real status bar icon is a dark monochrome template glyph (from a light
/// macOS wallpaper/menu bar) that should be inverted to white on Notch Island's pure-black drawer,
/// while keeping white glyphs and colorful icons pixel-identical.
public enum StatusIconContrastPolicy {
    public static func shouldInvertForDarkBackdrop(meanLuminance: Double, meanChroma: Double) -> Bool {
        meanChroma < 0.14 && meanLuminance < 0.42
    }
}
