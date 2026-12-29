import AppKit
import NotchIslandDomain
import SwiftUI

/// Level-26 pure-black opaque overlay covering the Rewritten Status Bar to the right of the notch.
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
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIslandRightBar"

        let hosting = FirstMouseHostingView(rootView: RightStatusBarView(controller: controller))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.black.cgColor
        contentView = hosting
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(geometry: ActiveDisplayGeometry, visible: Bool) {
        guard visible, geometry.rightBarWidth > 20 else {
            orderOut(nil)
            return
        }
        // Overlap 2pt under the notch edge so no pixel gap appears between the notch and right bar.
        let rect = CGRect(
            x: geometry.rightBarMinX - 2,
            y: geometry.barMinY,
            width: geometry.rightBarWidth + 2,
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
