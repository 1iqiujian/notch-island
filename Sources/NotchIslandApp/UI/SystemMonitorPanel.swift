import AppKit
import NotchIslandDomain
import QuartzCore
import SwiftUI

/// Independent level-27 non-activating obsidian capsule floating beside the physical notch (left or right).
/// While closed, hugs the exact menu-bar band (`barH`) with zero detail view allocation and zero idle CPU.
/// On click, expands into a single transparent canvas and drives a 120Hz C² `sminCubic` liquid fission
/// transition (splitting a glossy obsidian droplet from the capsule bottom and blooming into the detail card,
/// then smoothly coalescing back into the capsule on close before shrinking and releasing the detail view).
final class SystemMonitorPanel: NSPanel {
    private static let horizontalMargin: CGFloat = 12
    private static let detailTopGap: CGFloat = 8
    private static let expandedHorizontalPad: CGFloat = 18
    private static let expandedBottomPad: CGFloat = 24

    private weak var controller: NotchIslandController?
    private let canvasView: SystemMonitorCapsuleCanvasView
    private var noticePanel: SystemMonitorNoticePanel?

    private var lastGeometry: ActiveDisplayGeometry?
    private var lastPlacement: SystemMonitorPlacement = .off
    private var lastCapsuleWidth: CGFloat = 166
    private var lastHeat: MetricHeatLevel = .calm
    private var lastDetailOpen = false
    private var lastHasDetailFeedback = false
    private var isVisuallySuppressed = false

    init(controller: NotchIslandController) {
        self.controller = controller
        self.canvasView = SystemMonitorCapsuleCanvasView(controller: controller)
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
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
        title = "NotchIslandSystemMonitor"
        contentView = canvasView
        canvasView.onDetailSettledClosed = { [weak self] in
            self?.tightenFrameAfterDetailClose()
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func cancelOperation(_ sender: Any?) {
        controller?.handleCancelOperation()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    var isDetailPopoverVisible: Bool {
        canvasView.isDetailVisualActive
    }

    func containsPointInSelfOrDetail(_ appKitPoint: NSPoint) -> Bool {
        guard isVisible && !ignoresMouseEvents else { return false }
        return canvasView.containsInteractivePoint(atScreenPoint: appKitPoint)
    }

    func update(
        geometry: ActiveDisplayGeometry,
        placement: SystemMonitorPlacement,
        enabledMetrics: Set<SystemMonitorMetric>,
        snapshot: SystemMonitorSnapshot,
        suppressed: Bool,
        detailOpen: Bool,
        hasDetailFeedback: Bool = false,
        floatingNotice: String? = nil
    ) {
        let capsuleWidth = SystemMonitorCapsuleView.preferredWidth(
            metrics: enabledMetrics,
            hasTemperatureReading: snapshot.temperatureCelsius != nil
        )
        let heat = snapshot.overallHeat(enabledMetrics: enabledMetrics)

        lastGeometry = geometry
        lastPlacement = placement
        lastCapsuleWidth = capsuleWidth
        lastHeat = heat
        lastDetailOpen = detailOpen && !suppressed && placement.isEnabled
        lastHasDetailFeedback = hasDetailFeedback

        if let floatingNotice {
            showOrUpdateNoticePopover(geometry: geometry, message: floatingNotice)
        } else {
            closeNoticePopover()
        }

        guard placement.isEnabled else {
            canvasView.snapDetailClosedImmediately()
            if isVisible { orderOut(nil) }
            isVisuallySuppressed = false
            return
        }

        if suppressed && canvasView.isDetailVisualActive {
            canvasView.snapDetailClosedImmediately()
        }

        let targetDetailOpen = detailOpen && !suppressed
        let expandCanvas = targetDetailOpen || canvasView.isDetailVisualActive
        let layout = Self.computeCanvasLayout(
            geometry: geometry,
            placement: placement,
            capsuleWidth: capsuleWidth,
            hasDetailFeedback: hasDetailFeedback,
            expandedCanvas: expandCanvas
        )

        if frame != layout.windowFrame {
            setFrame(layout.windowFrame, display: true)
        }

        canvasView.syncState(
            barHeight: layout.barHeight,
            capsuleCenterX: layout.capsuleCenterX,
            capsuleWidth: capsuleWidth,
            detailTargetRect: layout.detailTargetRect,
            heat: heat,
            detailOpen: targetDetailOpen,
            expandedCanvas: expandCanvas
        )

        if !isVisible {
            alphaValue = suppressed ? 0 : 1
            ignoresMouseEvents = suppressed
            orderFrontRegardless()
        }

        if suppressed != isVisuallySuppressed {
            isVisuallySuppressed = suppressed
            ignoresMouseEvents = suppressed
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().alphaValue = suppressed ? 0.0 : 1.0
            }
        }
    }

    func closeDetailPopover() {
        lastDetailOpen = false
        canvasView.snapDetailClosedImmediately()
        tightenFrameAfterDetailClose()
    }

    func closeNoticePopover() {
        guard let noticePanel else { return }
        noticePanel.orderOut(nil)
        self.noticePanel = nil
    }

    private func tightenFrameAfterDetailClose() {
        guard let geometry = lastGeometry,
              lastPlacement.isEnabled,
              !lastDetailOpen,
              !canvasView.isDetailVisualActive
        else { return }
        let layout = Self.computeCanvasLayout(
            geometry: geometry,
            placement: lastPlacement,
            capsuleWidth: lastCapsuleWidth,
            hasDetailFeedback: lastHasDetailFeedback,
            expandedCanvas: false
        )
        if frame != layout.windowFrame {
            setFrame(layout.windowFrame, display: true)
        }
        canvasView.syncState(
            barHeight: layout.barHeight,
            capsuleCenterX: layout.capsuleCenterX,
            capsuleWidth: lastCapsuleWidth,
            detailTargetRect: layout.detailTargetRect,
            heat: lastHeat,
            detailOpen: false,
            expandedCanvas: false
        )
    }

    private func showOrUpdateNoticePopover(geometry: ActiveDisplayGeometry, message: String) {
        guard let controller else { return }
        if noticePanel == nil {
            noticePanel = SystemMonitorNoticePanel(message: message) { [weak controller] in
                controller?.dismissSystemMonitorFloatingNotice()
            }
        } else {
            noticePanel?.update(message: message) { [weak controller] in
                controller?.dismissSystemMonitorFloatingNotice()
            }
        }
        guard let noticePanel else { return }
        let width = noticePanel.preferredWidth
        let height: CGFloat = 34
        let screenMinX = CGFloat(geometry.screenFrame.x)
        let screenMaxX = CGFloat(geometry.screenFrame.x + geometry.screenFrame.width)
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let notchMidX = CGFloat(geometry.notchMinX + geometry.notchMaxX) * 0.5
        let desiredX = min(max(screenMinX + 12, notchMidX - width * 0.5), screenMaxX - width - 12)
        let desiredY = screenTopY - CGFloat(geometry.barHeight) - 10 - height
        let targetFrame = CGRect(x: desiredX, y: desiredY, width: width, height: height)
        if noticePanel.frame != targetFrame {
            noticePanel.setFrame(targetFrame, display: true)
        }
        if !noticePanel.isVisible {
            noticePanel.alphaValue = 0
            noticePanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                noticePanel.animator().alphaValue = 1
            }
        }
    }

    static func computeCapsuleHorizontalSpan(
        geometry: ActiveDisplayGeometry,
        placement: SystemMonitorPlacement,
        capsuleWidth: CGFloat
    ) -> (minX: CGFloat, maxX: CGFloat) {
        let screenMinX = CGFloat(geometry.screenFrame.x)
        let screenMaxX = CGFloat(geometry.screenFrame.x + geometry.screenFrame.width)
        switch placement {
        case .leftOfNotch:
            let maxX = CGFloat(geometry.notchMinX) - 8
            let minX = max(screenMinX + 8, maxX - capsuleWidth)
            return (minX, minX + capsuleWidth)
        case .rightOfNotch:
            let minX = CGFloat(geometry.notchMaxX) + 8
            let clampedMinX = min(minX, screenMaxX - capsuleWidth - 8)
            return (clampedMinX, clampedMinX + capsuleWidth)
        case .off:
            return (0, 0)
        }
    }

    private struct CanvasLayout {
        let windowFrame: CGRect
        let barHeight: CGFloat
        let capsuleCenterX: CGFloat
        let detailTargetRect: CGRect
    }

    private static func computeCanvasLayout(
        geometry: ActiveDisplayGeometry,
        placement: SystemMonitorPlacement,
        capsuleWidth: CGFloat,
        hasDetailFeedback: Bool,
        expandedCanvas: Bool
    ) -> CanvasLayout {
        let span = computeCapsuleHorizontalSpan(
            geometry: geometry,
            placement: placement,
            capsuleWidth: capsuleWidth
        )
        let barH = max(24, CGFloat(geometry.barHeight).rounded())
        let screenMinX = CGFloat(geometry.screenFrame.x)
        let screenMaxX = CGFloat(geometry.screenFrame.x + geometry.screenFrame.width)
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)

        let capsuleMidScreenX = (span.minX + span.maxX) * 0.5
        let detailW = SystemMonitorDetailView.panelWidth
        let detailH = SystemMonitorDetailView.preferredHeight(hasFeedback: hasDetailFeedback)
        let detailMinScreenX = min(
            max(screenMinX + 12, (capsuleMidScreenX - detailW * 0.5).rounded()),
            screenMaxX - detailW - 12
        )

        if !expandedCanvas {
            let winMinX = (span.minX - horizontalMargin).rounded()
            let winFrame = CGRect(
                x: winMinX,
                y: screenTopY - barH,
                width: capsuleWidth + horizontalMargin * 2,
                height: barH
            )
            let localCapsuleCenterX = capsuleMidScreenX - winMinX
            let localDetailRect = CGRect(
                x: detailMinScreenX - winMinX,
                y: barH + detailTopGap,
                width: detailW,
                height: detailH
            )
            return CanvasLayout(
                windowFrame: winFrame,
                barHeight: barH,
                capsuleCenterX: localCapsuleCenterX,
                detailTargetRect: localDetailRect
            )
        }

        let winMinX = min((span.minX - horizontalMargin).rounded(), detailMinScreenX - expandedHorizontalPad)
        let winMaxX = max((span.maxX + horizontalMargin).rounded(), detailMinScreenX + detailW + expandedHorizontalPad)
        let winHeight = barH + detailTopGap + detailH + expandedBottomPad
        let winFrame = CGRect(
            x: winMinX,
            y: screenTopY - winHeight,
            width: winMaxX - winMinX,
            height: winHeight
        )
        let localCapsuleCenterX = capsuleMidScreenX - winMinX
        let localDetailRect = CGRect(
            x: detailMinScreenX - winMinX,
            y: barH + detailTopGap,
            width: detailW,
            height: detailH
        )
        return CanvasLayout(
            windowFrame: winFrame,
            barHeight: barH,
            capsuleCenterX: localCapsuleCenterX,
            detailTargetRect: localDetailRect
        )
    }
}

// MARK: - Unified 120Hz Dual-Body Liquid Capsule & Detail Canvas

private final class SystemMonitorCapsuleCanvasView: NSView {
    private static let capsuleHeight: CGFloat = 26
    private static let detailCornerRadius: CGFloat = 16

    private weak var controller: NotchIslandController?
    private var dualSolver: DualLiquidFieldSolver?

    // Separated detail card layers (hidden while fused with capsule; appear seamlessly upon pinch-off).
    private let detailGlowLayer = CAShapeLayer()
    private let detailFillLayer = CAShapeLayer()
    private let detailRimGradientLayer = CAGradientLayer()
    private let detailRimMaskLayer = CAShapeLayer()
    private let detailMaskLayer = CAShapeLayer()
    private let detailClipView = FlippedContainerView()
    private var detailHost: FirstMouseHostingView<SystemMonitorDetailView>?

    // Capsule layers (render the SINGLE UNIFIED fused contour while connected, or the pill once separated).
    private let capsuleGlowLayer = CAShapeLayer()
    private let capsuleFillLayer = CAShapeLayer()
    private let capsuleRimGradientLayer = CAGradientLayer()
    private let capsuleRimMaskLayer = CAShapeLayer()
    private let capsuleHost: FirstMouseHostingView<SystemMonitorCapsuleView>

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    // Live 120Hz springs
    private var detailProgressSpring = Spring1D(value: 0)
    private var recoilSpring = Spring1D(value: 0)
    private var hoverScaleSpring = Spring1D(value: 1)
    private var detailHeightSpring = Spring1D(value: Double(SystemMonitorDetailView.basePanelHeight))
    private var wasLiquidConnected = false

    // Synchronized layout targets
    private var barHeight: CGFloat = 33
    private var capsuleCenterX: CGFloat = 95
    private var capsuleWidth: CGFloat = 166
    private var detailTargetRect: CGRect = .zero
    private var detailOpen = false
    private var isExpandedCanvas = false
    private var appliedHeat: MetricHeatLevel?

    private var liveDetailHitRect: CGRect = .zero
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    var onDetailSettledClosed: (() -> Void)?

    var isDetailVisualActive: Bool {
        detailOpen || detailProgressSpring.value > 0.004 || abs(detailProgressSpring.velocity) > 0.01
    }

    override var isFlipped: Bool { true }

    init(controller: NotchIslandController) {
        self.controller = controller
        self.capsuleHost = FirstMouseHostingView(rootView: SystemMonitorCapsuleView(controller: controller))
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true

        setupLayers()
        applyHeatStyleIfNeeded(.calm)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("SystemMonitorCapsuleCanvasView is created in code") }

    isolated deinit {
        stopDisplayLink()
    }

    private func setupLayers() {
        // Separated detail ambient halo (subtle white lift above pure-black dark apps).
        detailGlowLayer.fillColor = NSColor.black.cgColor
        detailGlowLayer.shadowColor = NSColor.white.cgColor
        detailGlowLayer.shadowOpacity = 0
        detailGlowLayer.shadowRadius = 10
        detailGlowLayer.shadowOffset = .zero
        detailGlowLayer.isHidden = true
        layer?.addSublayer(detailGlowLayer)

        // Separated detail obsidian card fill + soft drop shadow (pure black matches capsule fill with zero seam).
        detailFillLayer.fillColor = NSColor.black.cgColor
        detailFillLayer.shadowColor = NSColor.black.cgColor
        detailFillLayer.shadowOpacity = 0
        detailFillLayer.shadowRadius = 16
        detailFillLayer.shadowOffset = CGSize(width: 0, height: -5)
        detailFillLayer.isHidden = true
        layer?.addSublayer(detailFillLayer)

        // Separated detail directional glass rim.
        detailRimMaskLayer.fillColor = nil
        detailRimMaskLayer.strokeColor = NSColor.white.cgColor
        detailRimMaskLayer.lineWidth = 1.05

        detailRimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        detailRimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        detailRimGradientLayer.locations = [0.0, 0.45, 1.0]
        detailRimGradientLayer.colors = [
            NSColor.white.withAlphaComponent(0.34).cgColor,
            NSColor.white.withAlphaComponent(0.16).cgColor,
            NSColor.white.withAlphaComponent(0.10).cgColor
        ]
        detailRimGradientLayer.mask = detailRimMaskLayer
        detailRimGradientLayer.isHidden = true
        layer?.addSublayer(detailRimGradientLayer)

        // Independent flipped clip container so `detailMaskLayer` stays 1:1 with canvas coordinates
        // while `detailHost` inside applies its own subtle scale + glide entrance transform.
        detailClipView.wantsLayer = true
        detailClipView.layer?.backgroundColor = NSColor.clear.cgColor
        detailClipView.layer?.mask = detailMaskLayer
        detailClipView.isHidden = true
        addSubview(detailClipView)

        // Capsule (or unified liquid silhouette while connected) glow, fill & rim.
        capsuleGlowLayer.fillColor = NSColor.black.cgColor
        capsuleGlowLayer.shadowColor = NSColor.white.cgColor
        capsuleGlowLayer.shadowOpacity = 0.18
        capsuleGlowLayer.shadowRadius = 3.0
        capsuleGlowLayer.shadowOffset = .zero
        layer?.addSublayer(capsuleGlowLayer)

        capsuleFillLayer.fillColor = NSColor.black.cgColor
        capsuleFillLayer.shadowColor = NSColor.black.cgColor
        capsuleFillLayer.shadowOpacity = 0.24
        capsuleFillLayer.shadowRadius = 2.5
        capsuleFillLayer.shadowOffset = .zero
        layer?.addSublayer(capsuleFillLayer)

        capsuleRimMaskLayer.fillColor = nil
        capsuleRimMaskLayer.strokeColor = NSColor.white.cgColor
        capsuleRimMaskLayer.lineWidth = 1.15

        capsuleRimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        capsuleRimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        capsuleRimGradientLayer.locations = [0.0, 0.45, 1.0]
        capsuleRimGradientLayer.mask = capsuleRimMaskLayer
        layer?.addSublayer(capsuleRimGradientLayer)

        capsuleHost.sizingOptions = []
        capsuleHost.wantsLayer = true
        capsuleHost.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(capsuleHost)
    }

    private var baseCapsuleRect: CGRect {
        let effectiveH = min(Self.capsuleHeight, max(20, barHeight - 4))
        return CGRect(
            x: capsuleCenterX - capsuleWidth * 0.5,
            y: (barHeight - effectiveH) * 0.5,
            width: capsuleWidth,
            height: effectiveH
        )
    }

    func syncState(
        barHeight: CGFloat,
        capsuleCenterX: CGFloat,
        capsuleWidth: CGFloat,
        detailTargetRect: CGRect,
        heat: MetricHeatLevel,
        detailOpen: Bool,
        expandedCanvas: Bool
    ) {
        let openChanged = self.detailOpen != detailOpen
        let heightChanged = abs(self.detailTargetRect.height - detailTargetRect.height) > 0.5
        let geomChanged = abs(self.barHeight - barHeight) > 0.25
            || abs(self.capsuleCenterX - capsuleCenterX) > 0.25
            || abs(self.capsuleWidth - capsuleWidth) > 0.25
            || self.detailTargetRect != detailTargetRect
            || self.isExpandedCanvas != expandedCanvas

        self.barHeight = barHeight
        self.capsuleCenterX = capsuleCenterX
        self.capsuleWidth = capsuleWidth
        self.detailTargetRect = detailTargetRect
        self.detailOpen = detailOpen
        self.isExpandedCanvas = expandedCanvas

        // Clip strictly to the menu bar band at rest so bottom glow never leaks below the bar;
        // unclip inside the generously padded expanded canvas while the detail liquid card is active.
        layer?.masksToBounds = !expandedCanvas

        applyHeatStyleIfNeeded(heat)

        if detailOpen {
            ensureDetailHost()
        }

        if openChanged {
            detailProgressSpring.target = detailOpen ? 1.0 : 0.0
            if detailOpen {
                detailHeightSpring.snap(to: Double(detailTargetRect.height))
            }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                detailProgressSpring.snap(to: detailOpen ? 1.0 : 0.0)
                recoilSpring.snap(to: 0)
                wasLiquidConnected = false
                if !detailOpen {
                    releaseDetailHost()
                }
            } else {
                wakeAnimation()
            }
        } else if heightChanged && detailOpen {
            detailHeightSpring.target = Double(detailTargetRect.height)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                detailHeightSpring.snap(to: Double(detailTargetRect.height))
            } else {
                wakeAnimation()
            }
        }

        if geomChanged || openChanged || heightChanged {
            renderFrame()
            rebuildTrackingArea()
        }
    }

    func snapDetailClosedImmediately() {
        detailOpen = false
        detailProgressSpring.snap(to: 0)
        recoilSpring.snap(to: 0)
        hoverScaleSpring.snap(to: 1)
        wasLiquidConnected = false
        liveDetailHitRect = .zero
        stopDisplayLink()
        releaseDetailHost()
        renderFrame()
    }

    func containsInteractivePoint(atScreenPoint appKitPoint: NSPoint) -> Bool {
        guard let window else { return false }
        let winPt = window.convertPoint(fromScreen: appKitPoint)
        let local = convert(winPt, from: nil)
        if baseCapsuleRect.insetBy(dx: -3, dy: -3).contains(local) {
            return true
        }
        if detailOpen && !liveDetailHitRect.isEmpty && liveDetailHitRect.contains(local) {
            return true
        }
        return false
    }

    private func ensureDetailHost() {
        guard detailHost == nil, let controller else { return }
        let host = FirstMouseHostingView(rootView: SystemMonitorDetailView(controller: controller))
        host.sizingOptions = []
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.alphaValue = 0
        host.isHidden = true
        detailClipView.addSubview(host)
        detailHost = host
    }

    private func releaseDetailHost() {
        dualSolver = nil
        guard let host = detailHost else { return }
        host.removeFromSuperview()
        detailHost = nil
        detailClipView.isHidden = true
        detailMaskLayer.path = nil
    }

    override func layout() {
        super.layout()
        renderFrame()
        rebuildTrackingArea()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildTrackingArea()
    }

    private func rebuildTrackingArea() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        guard !bounds.isEmpty else { return }
        let area = NSTrackingArea(
            rect: baseCapsuleRect.insetBy(dx: -2, dy: -2),
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if baseCapsuleRect.insetBy(dx: -2, dy: -2).contains(local) {
            return self
        }
        if detailOpen, let detailHost, !detailHost.isHidden, liveDetailHitRect.contains(local) {
            return detailClipView.hitTest(local) ?? self
        }
        return nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateHoverSpringTarget()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateHoverSpringTarget()
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard baseCapsuleRect.insetBy(dx: -3, dy: -3).contains(local) else { return }
        isPressed = true
        updateHoverSpringTarget()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        updateHoverSpringTarget()
        let local = convert(event.locationInWindow, from: nil)
        if wasPressed && baseCapsuleRect.insetBy(dx: -3, dy: -3).contains(local) {
            controller?.toggleSystemMonitorDetail()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        guard baseCapsuleRect.insetBy(dx: -3, dy: -3).contains(local) else { return }
        controller?.showSystemMonitorContextMenu(anchoredTo: self, capsuleRect: baseCapsuleRect)
    }

    private func updateHoverSpringTarget() {
        let target: Double = isPressed ? 0.96 : (isHovered ? 1.03 : 1.0)
        hoverScaleSpring.target = target
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            hoverScaleSpring.snap(to: target)
            renderFrame()
        } else {
            wakeAnimation()
        }
    }

    // MARK: - 120Hz DisplayLink Spring Loop

    private func wakeAnimation() {
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        lastFrameTimestamp = 0
        displayLink?.isPaused = false
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTimestamp = 0
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt: Double
        if lastFrameTimestamp == 0 {
            dt = 1.0 / 120.0
        } else {
            dt = min(max(now - lastFrameTimestamp, 1.0 / 240.0), 1.0 / 30.0)
        }
        lastFrameTimestamp = now

        var active = false

        let opening = detailProgressSpring.target > 0.5
        active = detailProgressSpring.step(
            dt: dt,
            response: opening ? 0.44 : 0.31,
            dampingRatio: opening ? 0.82 : 0.90,
            positionEpsilon: 0.002,
            velocityEpsilon: 0.01
        ) || active

        active = recoilSpring.step(
            dt: dt,
            response: 0.28,
            dampingRatio: 0.68,
            positionEpsilon: 0.001,
            velocityEpsilon: 0.01
        ) || active

        active = hoverScaleSpring.step(
            dt: dt,
            response: 0.18,
            dampingRatio: 0.84,
            positionEpsilon: 0.001,
            velocityEpsilon: 0.01
        ) || active

        active = detailHeightSpring.step(
            dt: dt,
            response: 0.26,
            dampingRatio: 0.88,
            positionEpsilon: 0.25,
            velocityEpsilon: 0.5
        ) || active

        renderFrame()

        if !active {
            link.isPaused = true
            lastFrameTimestamp = 0
            if !detailOpen && detailProgressSpring.value <= 0.004 {
                wasLiquidConnected = false
                releaseDetailHost()
                onDetailSettledClosed?()
            }
        }
    }

    // MARK: - Unified Liquid Frame Renderer

    private func renderFrame() {
        guard !bounds.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scale = CGFloat(hoverScaleSpring.value)
        let baseCap = baseCapsuleRect
        let capW = baseCap.width * scale
        let capH = baseCap.height * scale
        let capRect = CGRect(
            x: baseCap.midX - capW * 0.5,
            y: baseCap.midY - capH * 0.5,
            width: capW,
            height: capH
        )
        let pureCapsulePath = CGPath(
            roundedRect: capRect,
            cornerWidth: capRect.height * 0.5,
            cornerHeight: capRect.height * 0.5,
            transform: nil
        )

        // Keep capsule content crisp & centered inside the pill.
        if capsuleHost.frame != baseCap {
            capsuleHost.frame = baseCap
        }
        if abs(scale - 1.0) > 0.001 {
            var tx = CATransform3DIdentity
            tx = CATransform3DTranslate(tx, baseCap.width * 0.5, baseCap.height * 0.5, 0)
            tx = CATransform3DScale(tx, scale, scale, 1)
            tx = CATransform3DTranslate(tx, -baseCap.width * 0.5, -baseCap.height * 0.5, 0)
            capsuleHost.layer?.transform = tx
        } else {
            capsuleHost.layer?.transform = CATransform3DIdentity
        }

        let rawP = detailProgressSpring.value
        let clampedP = min(max(rawP, 0.0), 1.0)
        let showDetail = detailProgressSpring.value > 0.004 || detailOpen

        guard showDetail, detailTargetRect.width > 0 else {
            wasLiquidConnected = false
            liveDetailHitRect = .zero
            applyCapsulePath(pureCapsulePath)
            hideDetailLayers()
            CATransaction.commit()
            return
        }

        let targetH = CGFloat(max(Double(SystemMonitorDetailView.basePanelHeight), detailHeightSpring.value))
        let targetRect = CGRect(
            x: detailTargetRect.minX,
            y: detailTargetRect.minY,
            width: detailTargetRect.width,
            height: targetH
        )

        if reduceMotion {
            liveDetailHitRect = targetRect
            applyCapsulePath(pureCapsulePath)
            let cardPath = CGPath(
                roundedRect: targetRect,
                cornerWidth: Self.detailCornerRadius,
                cornerHeight: Self.detailCornerRadius,
                transform: nil
            )
            applySeparatedDetailLayers(
                path: cardPath,
                targetRect: targetRect,
                liveRect: targetRect,
                shadowAlpha: Float(clampedP),
                rimAlpha: Float(clampedP),
                contentAlpha: CGFloat(clampedP),
                contentScale: 1.0,
                contentSlideY: 0
            )
            CATransaction.commit()
            return
        }

        // Continuous liquid division directly from the capsule's underside (visually verified across 9 key frames):
        // - Emerges strictly inside the capsule width (`~0.74 * capW`) from `capRect.midY` with soft drop corners
        //   (`min(halfH, 28) -> 16`), so the capsule's top edge stays 100% flat with zero jar-lid shoulder.
        // - Widens smoothly past capsule width only as the capillary neck stretches and separates (`0.28 -> 0.96`).
        let topDetachT = MotionCurves.smoothstep(edge0: 0.04, edge1: 0.70, x: clampedP)
        let bottomFlowT = MotionCurves.smoothstep(edge0: 0.0, edge1: 0.98, x: clampedP)
        let widthFlowT = MotionCurves.smoothstep(edge0: 0.28, edge1: 0.96, x: clampedP)
        let cornerMorphT = MotionCurves.smoothstep(edge0: 0.42, edge1: 0.90, x: clampedP)
        let overshootY = max(0.0, rawP - 1.0) * 4.5

        let startTopY = capRect.midY
        let startBottomY = capRect.maxY
        let startW = max(50.0, min(capRect.width * 0.74, targetRect.width * 0.62))

        let liveTopY = startTopY + (targetRect.minY - startTopY) * CGFloat(topDetachT) + CGFloat(overshootY * 0.45)
        let baseBottomY = startBottomY + (targetRect.maxY - startBottomY) * CGFloat(bottomFlowT) + CGFloat(overshootY)
        let baseW = startW + (targetRect.width - startW) * CGFloat(widthFlowT)

        let recoil = max(-0.035, min(0.035, recoilSpring.value))
        let baseH = max(capRect.height * 0.5, baseBottomY - liveTopY)
        let liveH = max(12.0, baseH * CGFloat(1.0 + recoil))
        let liveW = max(liveH, baseW * CGFloat(1.0 / sqrt(max(0.92, 1.0 + recoil))))

        let liveCenterX = capRect.midX + (targetRect.midX - capRect.midX) * CGFloat(widthFlowT)
        let liveRect = CGRect(
            x: liveCenterX - liveW * 0.5,
            y: liveTopY,
            width: liveW,
            height: liveH
        )
        let maxPillR = min(liveW, liveH) * 0.5
        let softDropR = min(maxPillR, 28.0)
        let liveCornerR = min(maxPillR, softDropR + (Self.detailCornerRadius - softDropR) * CGFloat(cornerMorphT))

        let protruding = Double(liveRect.maxY - capRect.maxY)
        let liveGap = Double(liveRect.minY - capRect.maxY)
        let maxK = 24.0
        let smoothK = (protruding > 0.35 && liveGap < 11.0)
            ? maxK * (1.0 - MotionCurves.smoothstep(edge0: 6.2, edge1: 10.8, x: liveGap))
            : 0.0

        var capsulePath = pureCapsulePath
        var detailPath = CGPath(
            roundedRect: liveRect,
            cornerWidth: min(liveCornerR, liveRect.width * 0.5),
            cornerHeight: min(liveCornerR, liveRect.height * 0.5),
            transform: nil
        )
        var isConnected = false

        if smoothK > 0.06 {
            let solver: DualLiquidFieldSolver
            if let existing = dualSolver {
                solver = existing
            } else {
                let created = DualLiquidFieldSolver()
                dualSolver = created
                solver = created
            }
            let neckCenter = Double(capRect.midX) * 0.75 + Double(liveRect.midX) * 0.25
            let field = DualLiquidFieldParams(
                topCenterX: Double(capRect.midX),
                topCenterY: Double(capRect.midY),
                topHalfWidth: Double(capRect.width * 0.5),
                topHalfHeight: Double(capRect.height * 0.5),
                topRadius: Double(capRect.height * 0.5),
                bottomCenterX: Double(liveRect.midX),
                bottomCenterY: Double(liveRect.midY),
                bottomHalfWidth: Double(liveRect.width * 0.5),
                bottomHalfHeight: Double(liveRect.height * 0.5),
                bottomRadius: Double(liveCornerR),
                smoothRadius: smoothK,
                neckCenterX: neckCenter,
                neckFocus: max(22.0, Double(capRect.width) * 0.38)
            )
            let solution = solver.solve(field, cellSize: 2.2)
            if solution.isConnected, let unified = solution.unifiedLoop, unified.count >= 4 {
                capsulePath = Self.makeClosedContourPath(loop: unified)
                isConnected = true
            } else {
                if let topLoop = solution.topLoop, topLoop.count >= 4 {
                    capsulePath = Self.makeClosedContourPath(loop: topLoop)
                }
                if let bottomLoop = solution.bottomLoop, bottomLoop.count >= 4 {
                    detailPath = Self.makeClosedContourPath(loop: bottomLoop)
                }
                isConnected = false
            }
        }

        // Whisper-subtle surface-tension recoil right as the capillary waist parts on open.
        if wasLiquidConnected && !isConnected && detailProgressSpring.velocity > 0.08 {
            recoilSpring.velocity -= 0.28
        }
        wasLiquidConnected = isConnected

        applyCapsulePath(capsulePath)

        if isConnected || protruding <= 0.35 {
            liveDetailHitRect = .zero
            hideDetailLayers()
        } else {
            liveDetailHitRect = liveRect
            let detachReveal = MotionCurves.smoothstep(edge0: 5.5, edge1: 10.5, x: liveGap)
            let shadowAlpha = Float(MotionCurves.smoothstep(edge0: 0.42, edge1: 0.90, x: clampedP) * detachReveal)
            let rimAlpha = Float(0.60 + 0.40 * detachReveal)
            let contentAlpha = CGFloat(MotionCurves.smoothstep(edge0: 0.48, edge1: 0.90, x: clampedP))
            let contentScale = CGFloat(0.96 + 0.04 * MotionCurves.smoothstep(edge0: 0.42, edge1: 0.96, x: clampedP))
            let contentSlideY = CGFloat((1.0 - MotionCurves.smoothstep(edge0: 0.42, edge1: 0.96, x: clampedP)) * -6.0)

            applySeparatedDetailLayers(
                path: detailPath,
                targetRect: targetRect,
                liveRect: liveRect,
                shadowAlpha: shadowAlpha,
                rimAlpha: rimAlpha,
                contentAlpha: contentAlpha,
                contentScale: contentScale,
                contentSlideY: contentSlideY
            )
        }

        CATransaction.commit()
    }

    private func applyCapsulePath(_ path: CGPath) {
        capsuleGlowLayer.path = path
        capsuleGlowLayer.shadowPath = path
        capsuleFillLayer.path = path
        capsuleFillLayer.shadowPath = path

        let gradFrame = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
        var localTx = CGAffineTransform(translationX: -gradFrame.minX, y: -gradFrame.minY)
        capsuleRimGradientLayer.frame = gradFrame
        capsuleRimMaskLayer.frame = capsuleRimGradientLayer.bounds
        capsuleRimMaskLayer.path = path.copy(using: &localTx)
    }

    private func applySeparatedDetailLayers(
        path: CGPath,
        targetRect: CGRect,
        liveRect: CGRect,
        shadowAlpha: Float,
        rimAlpha: Float,
        contentAlpha: CGFloat,
        contentScale: CGFloat,
        contentSlideY: CGFloat
    ) {
        detailFillLayer.isHidden = false
        detailFillLayer.path = path
        detailFillLayer.shadowOpacity = shadowAlpha * 0.44
        detailFillLayer.shadowPath = shadowAlpha > 0.01 ? path : nil

        if shadowAlpha > 0.01 {
            detailGlowLayer.isHidden = false
            detailGlowLayer.path = path
            detailGlowLayer.shadowOpacity = shadowAlpha * 0.14
            detailGlowLayer.shadowPath = path
        } else {
            detailGlowLayer.isHidden = true
            detailGlowLayer.path = nil
            detailGlowLayer.shadowOpacity = 0
            detailGlowLayer.shadowPath = nil
        }

        if rimAlpha > 0.01 {
            let rimFrame = path.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
            var localTx = CGAffineTransform(translationX: -rimFrame.minX, y: -rimFrame.minY)
            detailRimGradientLayer.isHidden = false
            detailRimGradientLayer.opacity = rimAlpha
            detailRimGradientLayer.frame = rimFrame
            detailRimMaskLayer.frame = detailRimGradientLayer.bounds
            detailRimMaskLayer.path = path.copy(using: &localTx)
        } else {
            detailRimGradientLayer.isHidden = true
            detailRimGradientLayer.opacity = 0
            detailRimMaskLayer.path = nil
        }

        guard let detailHost else { return }
        if detailClipView.frame != bounds {
            detailClipView.frame = bounds
        }
        if detailHost.frame != targetRect {
            detailHost.frame = targetRect
        }
        if contentAlpha > 0.005 {
            detailClipView.isHidden = false
            detailHost.isHidden = false
            detailHost.alphaValue = contentAlpha
            detailMaskLayer.path = path

            if abs(contentScale - 1.0) < 0.001 && abs(contentSlideY) < 0.1 {
                detailHost.layer?.transform = CATransform3DIdentity
            } else {
                var tx = CATransform3DIdentity
                let anchorX = liveRect.midX - targetRect.minX
                tx = CATransform3DTranslate(tx, anchorX, 0, 0)
                tx = CATransform3DScale(tx, contentScale, contentScale, 1)
                tx = CATransform3DTranslate(tx, -anchorX, contentSlideY, 0)
                detailHost.layer?.transform = tx
            }
        } else {
            detailClipView.isHidden = true
            detailHost.isHidden = true
            detailHost.alphaValue = 0
            detailMaskLayer.path = nil
        }
    }

    private func hideDetailLayers() {
        detailGlowLayer.isHidden = true
        detailGlowLayer.path = nil
        detailGlowLayer.shadowOpacity = 0
        detailGlowLayer.shadowPath = nil

        detailFillLayer.isHidden = true
        detailFillLayer.path = nil
        detailFillLayer.shadowOpacity = 0
        detailFillLayer.shadowPath = nil

        detailRimGradientLayer.isHidden = true
        detailRimGradientLayer.opacity = 0
        detailRimMaskLayer.path = nil

        detailClipView.isHidden = true
        detailMaskLayer.path = nil
        detailHost?.isHidden = true
        detailHost?.alphaValue = 0
    }

    private static func makeClosedContourPath(loop: [LiquidContourVertex]) -> CGPath {
        let path = CGMutablePath()
        guard loop.count >= 4 else { return path }
        path.move(to: CGPoint(x: CGFloat(loop[0].x), y: CGFloat(loop[0].y)))
        let n = loop.count
        for i in 0..<n {
            let p0 = loop[i]
            let p1 = loop[(i + 1) % n]
            let h = hypot(p1.x - p0.x, p1.y - p0.y) * (1.0 / 3.0)
            path.addCurve(
                to: CGPoint(x: CGFloat(p1.x), y: CGFloat(p1.y)),
                control1: CGPoint(x: CGFloat(p0.x + p0.tx * h), y: CGFloat(p0.y + p0.ty * h)),
                control2: CGPoint(x: CGFloat(p1.x - p1.tx * h), y: CGFloat(p1.y - p1.ty * h))
            )
        }
        path.closeSubpath()
        return path
    }

    private func applyHeatStyleIfNeeded(_ heat: MetricHeatLevel) {
        guard appliedHeat != heat else { return }
        appliedHeat = heat
        switch heat {
        case .critical:
            capsuleGlowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.29, blue: 0.25, alpha: 1).cgColor
            capsuleGlowLayer.shadowOpacity = 0.36
            capsuleGlowLayer.shadowRadius = 4.5
            capsuleRimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.84, blue: 0.82, alpha: 0.54).cgColor,
                NSColor(srgbRed: 1.0, green: 0.38, blue: 0.34, alpha: 0.40).cgColor,
                NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.28).cgColor
            ]
        case .warm:
            capsuleGlowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.64, blue: 0.08, alpha: 1).cgColor
            capsuleGlowLayer.shadowOpacity = 0.30
            capsuleGlowLayer.shadowRadius = 4.0
            capsuleRimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.92, blue: 0.78, alpha: 0.52).cgColor,
                NSColor(srgbRed: 1.0, green: 0.68, blue: 0.18, alpha: 0.36).cgColor,
                NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 0.26).cgColor
            ]
        case .calm:
            capsuleGlowLayer.shadowColor = NSColor.white.cgColor
            capsuleGlowLayer.shadowOpacity = 0.18
            capsuleGlowLayer.shadowRadius = 3.0
            capsuleRimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.46).cgColor,
                NSColor.white.withAlphaComponent(0.26).cgColor,
                NSColor.white.withAlphaComponent(0.16).cgColor
            ]
        }
    }
}

// MARK: - Flipped Clip Container

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Lazily Allocated Floating Notice Pill (0 idle footprint)

private final class SystemMonitorNoticePanel: NSPanel {
    private let hostView: FirstMouseHostingView<SystemMonitorNoticeView>
    private(set) var preferredWidth: CGFloat = 380

    init(message: String, onDismiss: @escaping () -> Void) {
        self.hostView = FirstMouseHostingView(
            rootView: SystemMonitorNoticeView(message: message, onDismiss: onDismiss)
        )
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 34),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NotchWindowLayout.islandLevel.rawValue + 1)
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIslandSystemMonitorNotice"
        contentView = hostView
        recomputeWidth()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func update(message: String, onDismiss: @escaping () -> Void) {
        hostView.rootView = SystemMonitorNoticeView(message: message, onDismiss: onDismiss)
        recomputeWidth()
    }

    private func recomputeWidth() {
        let fitting = hostView.fittingSize.width
        preferredWidth = min(540, max(220, ceil(fitting) + 8))
    }
}
