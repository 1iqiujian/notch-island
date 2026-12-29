import AppKit
import NotchIslandDomain

/// Optional TopNotch-style pure-black backdrop positioned strictly BELOW the native left App Menu Zone
/// (window level 23) so the top screen bezel reads as one uninterrupted pure-black strip.
final class LeftBackdropPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NotchWindowLayout.leftBackdropLevel
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIslandLeftBackdrop"
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func update(geometry: ActiveDisplayGeometry, visible: Bool) {
        guard visible, geometry.leftBarWidth > 1 else {
            orderOut(nil)
            return
        }
        // Extend 2pt under the notch edge so there is never a hairline wallpaper seam.
        let rect = CGRect(
            x: geometry.screenFrame.x,
            y: geometry.barMinY,
            width: geometry.leftBarWidth + 2,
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
