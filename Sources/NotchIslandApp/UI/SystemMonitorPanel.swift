import AppKit
import NotchIslandDomain
import QuartzCore
import SwiftUI

/// Independent level-27 non-activating obsidian capsule floating beside the physical notch (left or right).
/// Completely decoupled from `NotchIslandPanel`: yields smoothly when the main drawer expands or when
/// a long foreground app menu bar approaches the left edge of the notch, and creates the detail popover
/// lazily on click (destroying it immediately on close for 0 idle footprint).
final class SystemMonitorPanel: NSPanel {
    private static let capsuleHeight: CGFloat = 26
    private static let horizontalMargin: CGFloat = 12
    private static let notchGap: CGFloat = 8

    private weak var controller: NotchIslandController?
    private let canvasView: SystemMonitorCapsuleCanvasView
    private var detailPanel: SystemMonitorDetailPanel?
    private var noticePanel: SystemMonitorNoticePanel?

    private var lastCapsuleWidth: CGFloat = 166
    private var lastGeometry: ActiveDisplayGeometry?
    private var lastPlacement: SystemMonitorPlacement = .off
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
        detailPanel?.isVisible == true
    }

    func containsPointInSelfOrDetail(_ appKitPoint: NSPoint) -> Bool {
        if isVisible && !ignoresMouseEvents && frame.contains(appKitPoint) {
            return true
        }
        if let detailPanel, detailPanel.isVisible && detailPanel.frame.contains(appKitPoint) {
            return true
        }
        return false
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
        lastGeometry = geometry
        lastPlacement = placement

        if let floatingNotice {
            showOrUpdateNoticePopover(geometry: geometry, message: floatingNotice)
        } else {
            closeNoticePopover()
        }

        guard placement.isEnabled else {
            closeDetailPopover()
            if isVisible { orderOut(nil) }
            isVisuallySuppressed = false
            return
        }

        let capsuleWidth = SystemMonitorCapsuleView.preferredWidth(
            metrics: enabledMetrics,
            hasTemperatureReading: snapshot.temperatureCelsius != nil
        )
        lastCapsuleWidth = capsuleWidth

        let desiredFrame = Self.computePanelFrame(
            geometry: geometry,
            placement: placement,
            capsuleWidth: capsuleWidth
        )
        if frame != desiredFrame {
            setFrame(desiredFrame, display: true)
        }

        let heat = snapshot.overallHeat(enabledMetrics: enabledMetrics)
        canvasView.updateVisuals(capsuleWidth: capsuleWidth, heat: heat)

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

        if detailOpen && !suppressed {
            showOrUpdateDetailPopover(
                geometry: geometry,
                anchorFrame: desiredFrame,
                hasFeedback: hasDetailFeedback
            )
        } else {
            closeDetailPopover()
        }
    }

    func closeDetailPopover() {
        guard let detailPanel else { return }
        detailPanel.orderOut(nil)
        self.detailPanel = nil
    }

    func closeNoticePopover() {
        guard let noticePanel else { return }
        noticePanel.orderOut(nil)
        self.noticePanel = nil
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

    private func showOrUpdateDetailPopover(
        geometry: ActiveDisplayGeometry,
        anchorFrame: CGRect,
        hasFeedback: Bool
    ) {
        guard let controller else { return }
        if detailPanel == nil {
            detailPanel = SystemMonitorDetailPanel(controller: controller)
        }
        guard let detailPanel else { return }

        let screenMinX = CGFloat(geometry.screenFrame.x)
        let screenMaxX = CGFloat(geometry.screenFrame.x + geometry.screenFrame.width)
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let popW = SystemMonitorDetailView.panelWidth
        let popH = SystemMonitorDetailView.preferredHeight(hasFeedback: hasFeedback)

        let desiredX = min(
            max(screenMinX + 12, anchorFrame.midX - popW * 0.5),
            screenMaxX - popW - 12
        )
        let desiredY = screenTopY - CGFloat(geometry.barHeight) - 8 - popH
        let popFrame = CGRect(x: desiredX, y: desiredY, width: popW, height: popH)
        if detailPanel.frame != popFrame {
            detailPanel.setFrame(popFrame, display: true)
        }
        if !detailPanel.isVisible {
            detailPanel.alphaValue = 0
            detailPanel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                detailPanel.animator().alphaValue = 1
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
            let maxX = CGFloat(geometry.notchMinX) - notchGap
            let minX = max(screenMinX + 8, maxX - capsuleWidth)
            return (minX, minX + capsuleWidth)
        case .rightOfNotch:
            let minX = CGFloat(geometry.notchMaxX) + notchGap
            let clampedMinX = min(minX, screenMaxX - capsuleWidth - 8)
            return (clampedMinX, clampedMinX + capsuleWidth)
        case .off:
            return (0, 0)
        }
    }

    private static func computePanelFrame(
        geometry: ActiveDisplayGeometry,
        placement: SystemMonitorPlacement,
        capsuleWidth: CGFloat
    ) -> CGRect {
        let span = computeCapsuleHorizontalSpan(
            geometry: geometry,
            placement: placement,
            capsuleWidth: capsuleWidth
        )
        let barH = max(24, CGFloat(geometry.barHeight).rounded())
        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let panelW = capsuleWidth + horizontalMargin * 2
        // Span the exact integer menu-bar band [screenTopY - barH, screenTopY] so AppKit never rounds
        // a fractional window origin downward and bottom glow cannot bleed onto windows below the bar.
        return CGRect(
            x: (span.minX - horizontalMargin).rounded(),
            y: screenTopY - barH,
            width: panelW,
            height: barH
        )
    }
}

// MARK: - Obsidian Glass Rim & Hover/Click Host View

private final class SystemMonitorCapsuleCanvasView: NSView {
    private static let capsuleHeight: CGFloat = 26

    private weak var controller: NotchIslandController?
    private let glowLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()
    private let rimGradientLayer = CAGradientLayer()
    private let rimMaskLayer = CAShapeLayer()
    private let contentHost: FirstMouseHostingView<SystemMonitorCapsuleView>

    private var capsuleWidth: CGFloat = 166
    private var lastRenderedWidth: CGFloat = 0
    private var lastRenderedBounds: CGRect = .zero
    private var appliedHeat: MetricHeatLevel?
    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isPressed = false

    override var isFlipped: Bool { true }

    init(controller: NotchIslandController) {
        self.controller = controller
        self.contentHost = FirstMouseHostingView(rootView: SystemMonitorCapsuleView(controller: controller))
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true

        glowLayer.fillColor = NSColor.black.cgColor
        glowLayer.shadowColor = NSColor.white.cgColor
        glowLayer.shadowOpacity = 0.18
        glowLayer.shadowRadius = 3.0
        glowLayer.shadowOffset = .zero
        layer?.addSublayer(glowLayer)

        fillLayer.fillColor = NSColor.black.cgColor
        fillLayer.shadowColor = NSColor.black.cgColor
        fillLayer.shadowOpacity = 0.24
        fillLayer.shadowRadius = 2.5
        fillLayer.shadowOffset = .zero
        layer?.addSublayer(fillLayer)

        rimMaskLayer.fillColor = nil
        rimMaskLayer.strokeColor = NSColor.white.cgColor
        rimMaskLayer.lineWidth = 1.15

        rimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        rimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        rimGradientLayer.locations = [0.0, 0.45, 1.0]
        rimGradientLayer.mask = rimMaskLayer
        layer?.addSublayer(rimGradientLayer)

        contentHost.sizingOptions = []
        contentHost.wantsLayer = true
        contentHost.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(contentHost)

        applyHeatStyleIfNeeded(.calm)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("SystemMonitorCapsuleCanvasView is created in code") }

    private var capsuleRect: CGRect {
        let effectiveHeight = min(Self.capsuleHeight, max(20, bounds.height - 4))
        return CGRect(
            x: (bounds.width - capsuleWidth) * 0.5,
            y: (bounds.height - effectiveHeight) * 0.5,
            width: capsuleWidth,
            height: effectiveHeight
        )
    }

    func updateVisuals(capsuleWidth: CGFloat, heat: MetricHeatLevel) {
        let widthChanged = abs(self.capsuleWidth - capsuleWidth) > 0.25
        self.capsuleWidth = capsuleWidth
        applyHeatStyleIfNeeded(heat)
        if widthChanged || bounds != lastRenderedBounds {
            renderLayers()
        }
    }

    override func layout() {
        super.layout()
        renderLayers()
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
            rect: capsuleRect.insetBy(dx: -2, dy: -2),
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return capsuleRect.insetBy(dx: -2, dy: -2).contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyInteractiveScale()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        applyInteractiveScale()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        applyInteractiveScale()
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        applyInteractiveScale()
        let local = convert(event.locationInWindow, from: nil)
        if wasPressed && capsuleRect.insetBy(dx: -3, dy: -3).contains(local) {
            controller?.toggleSystemMonitorDetail()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let controller else { return }
        controller.showSystemMonitorContextMenu(anchoredTo: self, capsuleRect: capsuleRect)
    }

    private func applyInteractiveScale() {
        let scale: CGFloat = isPressed ? 0.96 : (isHovered ? 1.03 : 1.0)
        guard let layer else { return }
        let anim = CABasicAnimation(keyPath: "transform")
        anim.duration = 0.14
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        var t = CATransform3DIdentity
        if abs(scale - 1.0) > 0.001 {
            t = CATransform3DTranslate(t, bounds.midX, bounds.midY, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            t = CATransform3DTranslate(t, -bounds.midX, -bounds.midY, 0)
        }
        layer.add(anim, forKey: "hoverScale")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = t
        CATransaction.commit()
    }

    private func renderLayers() {
        guard !bounds.isEmpty else { return }
        guard abs(capsuleWidth - lastRenderedWidth) > 0.25 || bounds != lastRenderedBounds else { return }
        lastRenderedWidth = capsuleWidth
        lastRenderedBounds = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let rect = capsuleRect
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: rect.height * 0.5,
            cornerHeight: rect.height * 0.5,
            transform: nil
        )

        glowLayer.path = path
        glowLayer.shadowPath = path
        fillLayer.path = path
        fillLayer.shadowPath = path

        let gradFrame = rect.insetBy(dx: -2, dy: -2)
        var localTx = CGAffineTransform(translationX: -gradFrame.minX, y: -gradFrame.minY)
        rimGradientLayer.frame = gradFrame
        rimMaskLayer.frame = rimGradientLayer.bounds
        rimMaskLayer.path = path.copy(using: &localTx)

        if contentHost.frame != rect {
            contentHost.frame = rect
        }

        CATransaction.commit()
    }

    private func applyHeatStyleIfNeeded(_ heat: MetricHeatLevel) {
        guard appliedHeat != heat else { return }
        appliedHeat = heat
        switch heat {
        case .critical:
            glowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.29, blue: 0.25, alpha: 1).cgColor
            glowLayer.shadowOpacity = 0.36
            glowLayer.shadowRadius = 4.5
            rimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.84, blue: 0.82, alpha: 0.54).cgColor,
                NSColor(srgbRed: 1.0, green: 0.38, blue: 0.34, alpha: 0.40).cgColor,
                NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.28).cgColor
            ]
        case .warm:
            glowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.64, blue: 0.08, alpha: 1).cgColor
            glowLayer.shadowOpacity = 0.30
            glowLayer.shadowRadius = 4.0
            rimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.92, blue: 0.78, alpha: 0.52).cgColor,
                NSColor(srgbRed: 1.0, green: 0.68, blue: 0.18, alpha: 0.36).cgColor,
                NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 0.26).cgColor
            ]
        case .calm:
            glowLayer.shadowColor = NSColor.white.cgColor
            glowLayer.shadowOpacity = 0.18
            glowLayer.shadowRadius = 3.0
            rimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.46).cgColor,
                NSColor.white.withAlphaComponent(0.26).cgColor,
                NSColor.white.withAlphaComponent(0.16).cgColor
            ]
        }
    }
}

// MARK: - Lazily Allocated Obsidian Detail Popover Window

private final class SystemMonitorDetailPanel: NSPanel {
    private weak var controller: NotchIslandController?

    init(controller: NotchIslandController) {
        self.controller = controller
        super.init(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: SystemMonitorDetailView.panelWidth,
                height: SystemMonitorDetailView.basePanelHeight
            ),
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
        title = "NotchIslandSystemMonitorDetail"
        contentView = FirstMouseHostingView(rootView: SystemMonitorDetailView(controller: controller))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func cancelOperation(_ sender: Any?) {
        controller?.closeSystemMonitorDetail()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }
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
