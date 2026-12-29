import AppKit
import NotchIslandDomain

/// Level-27 constant-canvas borderless non-activating Dynamic Island panel.
/// Keeps a stable bounding frame anchored to the active display's top center so 120Hz `CADisplayLink`
/// spring animations never incur AppKit `NSWindow` backing-store reallocations or clipped frames.
final class NotchIslandPanel: NSPanel {
    private weak var controller: NotchIslandController?
    private let canvasView: LiquidNotchCanvasView

    init(controller: NotchIslandController) {
        self.controller = controller
        self.canvasView = LiquidNotchCanvasView(controller: controller)
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Must set isFloatingPanel before level: AppKit resets level to .floating (3).
        isFloatingPanel = true
        level = NotchWindowLayout.islandLevel
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIsland"
        contentView = canvasView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setTemporarilyClickThrough(_ enabled: Bool) {
        ignoresMouseEvents = enabled
    }

    override func cancelOperation(_ sender: Any?) {
        controller?.collapseNow()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 {
            keyDown(with: event)
        } else {
            super.sendEvent(event)
        }
    }

    func update(
        geometry: ActiveDisplayGeometry,
        state: IslandState,
        bubble: BuddingBubble?,
        preferredDrawerWidth: CGFloat,
        preferredDrawerHeight: CGFloat,
        dragHovering: Bool,
        visible: Bool
    ) {
        guard visible else {
            orderOut(nil)
            return
        }

        // Fixed generous canvas centered on the notch (wide enough for expanded drawer + right budding bubble + overshoot).
        let canvasWidth = min(CGFloat(geometry.screenFrame.width) - 24, max(preferredDrawerWidth + 140, 660))
        let canvasHeight: CGFloat = max(360, preferredDrawerHeight + 36)
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let centerX = CGFloat(geometry.notchMidX)
        let minX = min(
            max(CGFloat(geometry.screenFrame.x) + 12, centerX - canvasWidth * 0.5),
            CGFloat(geometry.screenFrame.x + geometry.screenFrame.width) - canvasWidth - 12
        )
        let desiredFrame = CGRect(x: minX, y: screenTopY - canvasHeight, width: canvasWidth, height: canvasHeight)
        if frame != desiredFrame {
            setFrame(desiredFrame, display: true)
        }

        canvasView.syncState(
            geometry: geometry,
            expanded: state.isExpanded,
            drawerWidth: preferredDrawerWidth,
            drawerHeight: preferredDrawerHeight,
            bubble: bubble,
            dragHovering: dragHovering
        )

        if !isVisible {
            orderFrontRegardless()
        }
    }
}
