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

    private var lastGeometry: ActiveDisplayGeometry?
    private var lastState: IslandState = .collapsed
    private var lastBubble: BuddingBubble?
    private var lastDrawerWidth: CGFloat = NotchWindowLayout.expandedWidth
    private var lastDrawerHeight: CGFloat = 196
    private var lastDragHovering = false

    func update(
        geometry: ActiveDisplayGeometry,
        state: IslandState,
        bubble: BuddingBubble?,
        preferredDrawerWidth: CGFloat,
        preferredDrawerHeight: CGFloat,
        dragHovering: Bool,
        visible: Bool
    ) {
        let previousBubble = lastBubble
        lastGeometry = geometry
        lastState = state
        lastBubble = bubble
        lastDrawerWidth = preferredDrawerWidth
        lastDrawerHeight = preferredDrawerHeight
        lastDragHovering = dragHovering

        guard visible else {
            orderOut(nil)
            return
        }

        // Keep a generous constant canvas ONLY while expanded or mid-collapse so 120Hz springs never resize the NSWindow;
        // while collapsed (including jelly hover and right-side budding bubbles), keep the panel frame tightly hugged
        // around the notch (+ active bubble) so transparent overhang NEVER intercepts clicks on the native right bar.
        let useTightFrame = !state.isExpanded && !canvasView.isExpandedVisualState
        let effectiveBubble = bubble ?? (canvasView.isShowingBubbleVisualState ? previousBubble : nil)
        let desiredFrame = Self.computePanelFrame(
            geometry: geometry,
            bubble: effectiveBubble,
            preferredDrawerWidth: preferredDrawerWidth,
            preferredDrawerHeight: preferredDrawerHeight,
            tightCollapsed: useTightFrame
        )
        if frame != desiredFrame {
            setFrame(desiredFrame, display: true)
        }

        canvasView.onAnimationSettled = { [weak self] in
            self?.tightenFrameIfCollapsedAndSettled()
        }

        canvasView.syncState(
            geometry: geometry,
            windowMinX: desiredFrame.minX,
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

    private func tightenFrameIfCollapsedAndSettled() {
        guard let geometry = lastGeometry,
              !lastState.isExpanded,
              !canvasView.isExpandedVisualState,
              isVisible
        else { return }
        let effectiveBubble = lastBubble ?? (canvasView.isShowingBubbleVisualState ? lastBubble : nil)
        let tightFrame = Self.computePanelFrame(
            geometry: geometry,
            bubble: effectiveBubble,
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
            dragHovering: lastDragHovering
        )
    }

    private static func computePanelFrame(
        geometry: ActiveDisplayGeometry,
        bubble: BuddingBubble?,
        preferredDrawerWidth: CGFloat,
        preferredDrawerHeight: CGFloat,
        tightCollapsed: Bool
    ) -> CGRect {
        let screenMinX = CGFloat(geometry.screenFrame.x)
        let screenMaxX = CGFloat(geometry.screenFrame.x + geometry.screenFrame.width)
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let centerX = CGFloat(geometry.notchMidX)

        if tightCollapsed {
            // Strictly hug the physical notch (+ jelly margin) and right-side budding bubble only,
            // leaving every pixel of the native right menu bar and desktop below 100% unobstructed.
            let leftHalf: CGFloat = CGFloat(geometry.notchWidth) * 0.5 + 26
            let rightBubbleExtra: CGFloat = switch bubble {
            case .hud: 142
            case .task: 134
            case .unread(let summary):
                (summary.totalBadge.displayText?.count ?? 0) >= 3 ? 84 : 76
            case nil: 0
            }
            let rightHalf: CGFloat = CGFloat(geometry.notchWidth) * 0.5 + 26 + rightBubbleExtra
            let minX = max(screenMinX, centerX - leftHalf)
            let maxX = min(screenMaxX, centerX + rightHalf)
            let height: CGFloat = CGFloat(geometry.barHeight) + 22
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
