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
        canvasView.onAnimationSettled = { [weak self] in
            self?.tightenFrameIfCollapsedAndSettled()
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setTemporarilyClickThrough(_ enabled: Bool) {
        ignoresMouseEvents = enabled
        CATransaction.flush()
    }

    func containsInteractivePoint(atScreenPoint appKitPoint: NSPoint) -> Bool {
        guard isVisible, !ignoresMouseEvents else { return false }
        return canvasView.containsInteractivePoint(atScreenPoint: appKitPoint)
    }

    override func cancelOperation(_ sender: Any?) {
        controller?.handleCancelOperation()
    }

    override func keyDown(with event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4E49 {
            return
        }
        if event.keyCode == 53 {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 {
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4E49 {
                return
            }
            keyDown(with: event)
        } else {
            super.sendEvent(event)
        }
    }

    private var lastGeometry: ActiveDisplayGeometry?
    private var lastState: IslandState = .collapsed
    private var lastBubble: BuddingBubble?
    private var lastBubbleStackExpanded = false
    private var lastDrawerWidth: CGFloat = NotchWindowLayout.expandedWidth
    private var lastDrawerHeight: CGFloat = 196
    private var lastDragHovering = false

    func update(
        geometry: ActiveDisplayGeometry,
        state: IslandState,
        bubble: BuddingBubble?,
        bubbleStackExpanded: Bool,
        preferredDrawerWidth: CGFloat,
        preferredDrawerHeight: CGFloat,
        dragHovering: Bool,
        visible: Bool
    ) {
        let previousBubble = lastBubble
        lastGeometry = geometry
        lastState = state
        lastBubble = bubble
        lastBubbleStackExpanded = bubbleStackExpanded
        lastDrawerWidth = preferredDrawerWidth
        lastDrawerHeight = preferredDrawerHeight
        lastDragHovering = dragHovering

        guard visible else {
            orderOut(nil)
            return
        }

        // Keep a generous constant canvas while expanded or mid-collapse so 120Hz springs never resize the NSWindow;
        // while collapsed, hug the notch tightly (widening cleanly ONLY while the bottom multi-bubble fan is expanded;
        // transparent top areas outside the notch return `nil` from `hitTest` so the native menu bar stays untouched).
        let useTightFrame = !state.isExpanded && !canvasView.isExpandedVisualState
        let effectiveBubble = bubble ?? (canvasView.isShowingBubbleVisualState ? previousBubble : nil)
        let expandBubbleFrame = bubbleStackExpanded || canvasView.isBubbleStackExpandedVisualState
        let expandedBubbleRowWidth = expandBubbleFrame
            ? LiquidNotchCanvasView.estimatedExpandedBubbleRowWidth(for: effectiveBubble)
            : 0
        let desiredFrame = Self.computePanelFrame(
            geometry: geometry,
            bubble: effectiveBubble,
            expandedBubbleRowWidth: expandedBubbleRowWidth,
            preferredDrawerWidth: preferredDrawerWidth,
            preferredDrawerHeight: preferredDrawerHeight,
            tightCollapsed: useTightFrame
        )
        if frame != desiredFrame {
            setFrame(desiredFrame, display: true)
        }

        canvasView.syncState(
            geometry: geometry,
            windowMinX: desiredFrame.minX,
            expanded: state.isExpanded,
            drawerWidth: preferredDrawerWidth,
            drawerHeight: preferredDrawerHeight,
            bubble: bubble,
            bubbleStackExpanded: bubbleStackExpanded,
            dragHovering: dragHovering
        )

        if !isVisible {
            orderFrontRegardless()
        }
    }

    private func tightenFrameIfCollapsedAndSettled() {
        guard let geometry = lastGeometry,
              !lastState.isExpanded,
              !canvasView.isExpandedVisualState,
              isVisible
        else { return }
        let expandBubbleFrame = lastBubbleStackExpanded || canvasView.isBubbleStackExpandedVisualState
        let expandedBubbleRowWidth = expandBubbleFrame
            ? LiquidNotchCanvasView.estimatedExpandedBubbleRowWidth(for: lastBubble)
            : 0
        let tightFrame = Self.computePanelFrame(
            geometry: geometry,
            bubble: lastBubble,
            expandedBubbleRowWidth: expandedBubbleRowWidth,
            preferredDrawerWidth: lastDrawerWidth,
            preferredDrawerHeight: lastDrawerHeight,
            tightCollapsed: true
        )
        guard frame != tightFrame else { return }
        setFrame(tightFrame, display: true)
        canvasView.syncState(
            geometry: geometry,
            windowMinX: tightFrame.minX,
            expanded: false,
            drawerWidth: lastDrawerWidth,
            drawerHeight: lastDrawerHeight,
            bubble: lastBubble,
            bubbleStackExpanded: lastBubbleStackExpanded,
            dragHovering: lastDragHovering
        )
    }

    private static func computePanelFrame(
        geometry: ActiveDisplayGeometry,
        bubble: BuddingBubble?,
        expandedBubbleRowWidth: CGFloat,
        preferredDrawerWidth: CGFloat,
        preferredDrawerHeight: CGFloat,
        tightCollapsed: Bool
    ) -> CGRect {
        let screenMinX = CGFloat(geometry.screenFrame.x)
        let screenMaxX = CGFloat(geometry.screenFrame.x + geometry.screenFrame.width)
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let centerX = CGFloat(geometry.notchMidX)

        if tightCollapsed {
            // All budding bubbles drop cleanly beneath the physical notch; widen horizontally only
            // while the multi-bubble stack is fanned out (menu bar bands left/right stay click-through).
            let baseHalfWidth = max(CGFloat(geometry.notchWidth) * 0.5 + 26, 138)
            let halfWidth = expandedBubbleRowWidth > 0
                ? max(baseHalfWidth, expandedBubbleRowWidth * 0.5 + 32)
                : baseHalfWidth
            let minX = max(screenMinX + 8, centerX - halfWidth)
            let maxX = min(screenMaxX - 8, centerX + halfWidth)
            let height: CGFloat = bubble == nil
                ? CGFloat(geometry.barHeight) + 22
                : CGFloat(geometry.barHeight) + 60
            return CGRect(x: minX, y: screenTopY - height, width: max(120, maxX - minX), height: height)
        }

        let canvasWidth = min(CGFloat(geometry.screenFrame.width) - 24, max(preferredDrawerWidth + 140, 660))
        let canvasHeight: CGFloat = max(360, preferredDrawerHeight + 36)
        let minX = min(
            max(screenMinX + 12, centerX - canvasWidth * 0.5),
            screenMaxX - canvasWidth - 12
        )
        return CGRect(x: minX, y: screenTopY - canvasHeight, width: canvasWidth, height: canvasHeight)
    }
}
