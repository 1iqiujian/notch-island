import AppKit
import NotchIslandDomain
import SwiftUI

/// Level-26 opaque overlay covering the Rewritten Status Bar to the right of the notch.
/// Renders the wallpaper-matched backdrop sampled from desktop layers (`windowLayer < 0`)
/// so the right bar unifies visually with the left native menu bar while blocking native icon bleed-through.
final class RightStatusBarPanel: NSPanel {
    private weak var controller: NotchIslandController?

    init(controller: NotchIslandController) {
        self.controller = controller
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Always set isFloatingPanel before level: AppKit's setter resets level to .floating (3).
        isFloatingPanel = true
        level = NotchWindowLayout.rightBarLevel
        becomesKeyOnlyIfNeeded = true
        isOpaque = true
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIslandRightBar"

        let hosting = FirstMouseHostingView(rootView: RightStatusBarView(controller: controller))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func update(geometry: ActiveDisplayGeometry, visible: Bool) {
        guard visible, geometry.rightBarWidth > 20 else {
            orderOut(nil)
            return
        }
        // Align flush with the right edge of the physical notch so the black notch edge stays razor clean.
        let rect = CGRect(
            x: geometry.rightBarMinX,
            y: geometry.barMinY,
            width: geometry.rightBarWidth,
            height: geometry.barHeight
        )
        if frame != rect {
            setFrame(rect, display: true)
        }
        if !isVisible {
            orderFrontRegardless()
        }
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
