import AppKit
import NotchIslandDomain
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// High-refresh (120Hz ProMotion `CADisplayLink`) GPU-backed renderer for the obsidian Notch Island:
/// - Jelly hover feedback with cursor-coupled magnetic micro-squish (no auto-expand)
/// - Click-to-unfurl top-to-bottom spring animation with subtle peak elastic overshoot & settle
/// - Right-side budding liquid bubbles (Notification Number Bubble & Status Capsule Bubble) with metaball pinch-off
/// - Zero `NSWindow` frame resizing during transitions so zero frames are ever dropped
final class LiquidNotchCanvasView: NSView {
    private weak var controller: NotchIslandController?
    private let drawerHost: NSHostingView<NotchDrawerContentView>
    private let bubbleHost: NSHostingView<BuddingBubbleContentView>
    private let dragStripView: NotchDragStripView

    private let islandLayer = CAShapeLayer()
    private let rimLayer = CAShapeLayer()
    private let bubbleShadowLayer = CAShapeLayer()
    private let bubbleNeckLayer = CAShapeLayer()
    private let bubbleBodyLayer = CAShapeLayer()
    private let bubbleRimLayer = CAShapeLayer()
    private let drawerMaskLayer = CAShapeLayer()
    private let externalIndicatorLayer = CALayer()

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0

    // MARK: - Live 120Hz Springs

    private var widthSpring = Spring1D(value: 185)
    private var heightSpring = Spring1D(value: 33)
    private var topRadiusSpring = Spring1D(value: 8)
    private var bottomRadiusSpring = Spring1D(value: 11)
    private var jellyOffsetXSpring = Spring1D(value: 0)
    private var jellyDepthSpring = Spring1D(value: 0)
    private var bubbleAppearSpring = Spring1D(value: 0)
    private var bubbleWidthSpring = Spring1D(value: 58)
    private var bubbleHoverSpring = Spring1D(value: 1)

    // MARK: - Targets & Interaction State

    private var baseNotchWidth: CGFloat = 185
    private var baseBarHeight: CGFloat = 33
    private var notchCenterInCanvasX: CGFloat = 0
    private var hasPhysicalNotch = true
    private var isExpanded = false
    private var expandedWidth: CGFloat = NotchWindowLayout.expandedWidth
    private var expandedHeight: CGFloat = 196
    private var hasActiveBubble = false
    private var activeBubbleIsTask = false
    private var targetBubbleWidth: CGFloat = 58
    private var isDragHovering = false

    var onAnimationSettled: (() -> Void)?

    var isAnimating: Bool {
        displayLink.map { !$0.isPaused } ?? false
    }

    var isExpandedVisualState: Bool {
        isExpanded || heightSpring.value > Double(baseBarHeight) + 12
    }

    var isShowingBubbleVisualState: Bool {
        hasActiveBubble || bubbleAppearSpring.value > 0.02
    }

    private var isHoveringNotch = false
    private var isPressingNotch = false
    private var isHoveringBubble = false
    private var isHoveringBubbleClose = false
    private var isPressingBubble = false
    private var pointerOffsetNormalizedX: Double = 0
    private var pointerDepthNormalizedY: Double = 0

    private var liveNotchHitRect: CGRect = .zero
    private var liveBubbleHitRect: CGRect = .zero
    private var hoverTrackingArea: NSTrackingArea?
    private struct SyncState: Equatable {
        let geometry: ActiveDisplayGeometry
        let windowMinX: CGFloat
        let expanded: Bool
        let drawerWidth: CGFloat
        let drawerHeight: CGFloat
        let bubble: BuddingBubble?
        let dragHovering: Bool
    }

    private var lastSyncState: SyncState?

    override var isFlipped: Bool { true }

    init(controller: NotchIslandController) {
        self.controller = controller
        self.drawerHost = FirstMouseHostingView(rootView: NotchDrawerContentView(controller: controller))
        self.bubbleHost = FirstMouseHostingView(rootView: BuddingBubbleContentView(controller: controller))
        self.dragStripView = NotchDragStripView(controller: controller)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        setupLayers()
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("LiquidNotchCanvasView is created in code")
    }

    isolated deinit {
        stopDisplayLink()
    }

    private func setupLayers() {
        bubbleShadowLayer.fillColor = NSColor.black.cgColor
        bubbleShadowLayer.shadowColor = NSColor.black.cgColor
        bubbleShadowLayer.shadowOpacity = 0.34
        bubbleShadowLayer.shadowRadius = 7
        bubbleShadowLayer.shadowOffset = CGSize(width: 0, height: -3)
        layer?.addSublayer(bubbleShadowLayer)

        // Separate solid-black layers for neck, droplet, and island so overlapping paths
        // NEVER cancel out under CGPath winding rules at any animation frame.
        bubbleNeckLayer.fillColor = NSColor.black.cgColor
        layer?.addSublayer(bubbleNeckLayer)

        bubbleBodyLayer.fillColor = NSColor.black.cgColor
        layer?.addSublayer(bubbleBodyLayer)

        islandLayer.fillColor = NSColor.black.cgColor
        islandLayer.shadowColor = NSColor.black.cgColor
        islandLayer.shadowOpacity = 0
        islandLayer.shadowRadius = 18
        islandLayer.shadowOffset = CGSize(width: 0, height: -6)
        layer?.addSublayer(islandLayer)

        bubbleRimLayer.fillColor = NSColor.clear.cgColor
        bubbleRimLayer.strokeColor = NSColor.white.withAlphaComponent(0.13).cgColor
        bubbleRimLayer.lineWidth = 0.75
        bubbleRimLayer.opacity = 0
        layer?.addSublayer(bubbleRimLayer)

        rimLayer.fillColor = NSColor.clear.cgColor
        rimLayer.strokeColor = NSColor.white.withAlphaComponent(0.11).cgColor
        rimLayer.lineWidth = 0.75
        rimLayer.opacity = 0
        layer?.addSublayer(rimLayer)

        externalIndicatorLayer.backgroundColor = NSColor.white.withAlphaComponent(0.28).cgColor
        externalIndicatorLayer.cornerRadius = 1.5
        externalIndicatorLayer.opacity = 0
        layer?.addSublayer(externalIndicatorLayer)
    }

    private func setupSubviews() {
        dragStripView.wantsLayer = true
        dragStripView.layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(dragStripView)

        drawerHost.sizingOptions = []
        drawerHost.wantsLayer = true
        drawerHost.layer?.backgroundColor = NSColor.clear.cgColor
        drawerHost.layer?.mask = drawerMaskLayer
        drawerHost.isHidden = true
        addSubview(drawerHost)

        bubbleHost.sizingOptions = []
        bubbleHost.wantsLayer = true
        bubbleHost.layer?.backgroundColor = NSColor.clear.cgColor
        bubbleHost.isHidden = true
        addSubview(bubbleHost)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ensureDisplayLink()
            wakeAnimation()
        } else {
            stopDisplayLink()
        }
    }

    override func layout() {
        super.layout()
        renderFrame()
        updateTrackingArea()
    }

    // MARK: - External State Sync

    func syncState(
        geometry: ActiveDisplayGeometry,
        windowMinX: CGFloat,
        expanded: Bool,
        drawerWidth: CGFloat,
        drawerHeight: CGFloat,
        bubble: BuddingBubble?,
        dragHovering: Bool
    ) {
        let next = SyncState(
            geometry: geometry,
            windowMinX: windowMinX,
            expanded: expanded,
            drawerWidth: drawerWidth,
            drawerHeight: drawerHeight,
            bubble: bubble,
            dragHovering: dragHovering
        )
        guard lastSyncState != next || isAnimating else { return }
        let isFirstSync = lastSyncState == nil
        lastSyncState = next

        let nextNotchW = CGFloat(geometry.notchWidth)
        let nextBarH = CGFloat(geometry.barHeight)
        let geometryChanged = abs(nextNotchW - baseNotchWidth) > 0.5
            || abs(nextBarH - baseBarHeight) > 0.5
            || geometry.hasPhysicalNotch != hasPhysicalNotch

        baseNotchWidth = nextNotchW
        baseBarHeight = nextBarH
        notchCenterInCanvasX = CGFloat(geometry.notchMidX) - windowMinX
        hasPhysicalNotch = geometry.hasPhysicalNotch
        expandedWidth = drawerWidth
        expandedHeight = drawerHeight
        isDragHovering = dragHovering

        let wasExpanded = isExpanded
        isExpanded = expanded
        if expanded && !wasExpanded {
            isHoveringNotch = false
            isPressingNotch = false
            pointerOffsetNormalizedX = 0
            pointerDepthNormalizedY = 0
        }

        if let bubble, !expanded {
            hasActiveBubble = true
            switch bubble {
            case .hud:
                activeBubbleIsTask = false
                targetBubbleWidth = 122
            case .task(let summary):
                activeBubbleIsTask = true
                let chars = summary.compactText.count
                targetBubbleWidth = min(132, max(88, CGFloat(chars) * 11 + 36))
            case .unread(let summary):
                activeBubbleIsTask = false
                let countText = summary.totalBadge.displayText ?? ""
                targetBubbleWidth = countText.count >= 3 ? 62 : 54
            }
        } else {
            hasActiveBubble = false
            activeBubbleIsTask = false
            if isHoveringBubble || isHoveringBubbleClose {
                isHoveringBubble = false
                isHoveringBubbleClose = false
                controller?.setTaskBubbleHover(hovered: false, closeHovered: false)
            }
        }

        if isFirstSync || geometryChanged {
            if !isExpanded {
                widthSpring.snap(to: Double(collapsedBaseWidth))
                heightSpring.snap(to: Double(baseBarHeight))
                topRadiusSpring.snap(to: 8)
                bottomRadiusSpring.snap(to: 11)
            }
            if !hasActiveBubble {
                bubbleAppearSpring.snap(to: 0)
                bubbleWidthSpring.snap(to: Double(targetBubbleWidth))
            }
        }

        updateSpringTargets()
        renderFrame()
        wakeAnimation()
    }

    private var collapsedBaseWidth: CGFloat {
        // Cover the physical notch plus its outward concave ear flare cleanly.
        baseNotchWidth + 16
    }

    private func updateSpringTargets() {
        if isExpanded {
            widthSpring.target = Double(expandedWidth)
            heightSpring.target = Double(expandedHeight)
            topRadiusSpring.target = 16
            bottomRadiusSpring.target = 25
            jellyOffsetXSpring.target = 0
            jellyDepthSpring.target = 0
            bubbleAppearSpring.target = 0
            bubbleHoverSpring.target = 1
        } else {
            let pressWidthDelta: Double = isPressingNotch ? -5.0 : 0.0
            let pressHeightDelta: Double = isPressingNotch ? 2.5 : 0.0
            let hoverWidthBoost: Double = isHoveringNotch ? 16.0 : 0.0
            let hoverHeightBoost: Double = isHoveringNotch ? 6.0 : 0.0

            widthSpring.target = Double(collapsedBaseWidth) + hoverWidthBoost + pressWidthDelta
            heightSpring.target = Double(baseBarHeight) + hoverHeightBoost + pressHeightDelta
            topRadiusSpring.target = isHoveringNotch ? 10.5 : 8.0
            bottomRadiusSpring.target = isHoveringNotch ? 14.5 : 11.0
            jellyOffsetXSpring.target = isHoveringNotch
                ? MotionCurves.rubberband(pointerOffsetNormalizedX * 6.0, limit: 7.0)
                : 0
            jellyDepthSpring.target = isHoveringNotch
                ? max(0, pointerDepthNormalizedY) * 3.8
                : 0

            // Keep the droplet absorbed inside the retracting drawer until the drawer almost reaches
            // the physical notch, then spit the liquid droplet back out smoothly with a metaball stretch.
            let drawerNearlyCollapsed = heightSpring.value <= Double(baseBarHeight) + 18.0
            let shouldShowBubbleNow = hasActiveBubble && drawerNearlyCollapsed
            bubbleAppearSpring.target = shouldShowBubbleNow ? 1.0 : 0.0
            let hoverCloseExtra: Double = (activeBubbleIsTask && isHoveringBubble) ? 22.0 : 0.0
            bubbleWidthSpring.target = Double(targetBubbleWidth) + hoverCloseExtra
            let bubbleScale: Double = isPressingBubble ? 0.94 : (isHoveringBubble ? 1.04 : 1.0)
            bubbleHoverSpring.target = shouldShowBubbleNow ? bubbleScale : 1.0
        }
    }

    // MARK: - 120Hz DisplayLink Engine

    private func ensureDisplayLink() {
        guard displayLink == nil, let screen = window?.screen ?? NotchWindowLayout.activeScreen() else { return }
        let link = screen.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func wakeAnimation() {
        if displayLink == nil { ensureDisplayLink() }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            snapAllSprings()
            renderFrame()
            return
        }
        lastFrameTimestamp = CACurrentMediaTime()
        displayLink?.isPaused = false
    }

    private func snapAllSprings() {
        widthSpring.snap(to: widthSpring.target)
        heightSpring.snap(to: heightSpring.target)
        topRadiusSpring.snap(to: topRadiusSpring.target)
        bottomRadiusSpring.snap(to: bottomRadiusSpring.target)
        jellyOffsetXSpring.snap(to: jellyOffsetXSpring.target)
        jellyDepthSpring.snap(to: jellyDepthSpring.target)
        bubbleAppearSpring.snap(to: bubbleAppearSpring.target)
        bubbleWidthSpring.snap(to: bubbleWidthSpring.target)
        bubbleHoverSpring.snap(to: bubbleHoverSpring.target)
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let rawDt = lastFrameTimestamp > 0 ? (now - lastFrameTimestamp) : (link.targetTimestamp - link.timestamp)
        lastFrameTimestamp = now
        let dt = rawDt > 0 ? rawDt : (1.0 / 120.0)

        updateSpringTargets()

        // Asymmetric physics profiles tuned for tactile jelly hover & top-to-bottom elastic unfurl:
        let widthResponse: Double
        let widthDamping: Double
        let heightResponse: Double
        let heightDamping: Double

        if isExpanded {
            // Unfurl: height leads slightly ahead of width so black obsidian pours DOWN out of the notch,
            // with ~4.5% subtle elastic peak overshoot before settling smoothly back.
            heightResponse = 0.37
            heightDamping = 0.70
            widthResponse = 0.43
            widthDamping = 0.72
        } else if heightSpring.value > Double(baseBarHeight) + 18 {
            // Collapsing back UP into the notch: crisp & clean tuck with gentle finish.
            widthResponse = 0.28
            widthDamping = 0.87
            heightResponse = 0.31
            heightDamping = 0.85
        } else {
            // Jelly hover & release: playful elastic gelatinous feedback.
            widthResponse = 0.34
            widthDamping = 0.58
            heightResponse = 0.36
            heightDamping = 0.58
        }

        var active = false
        active = widthSpring.step(dt: dt, response: widthResponse, dampingRatio: widthDamping) || active
        active = heightSpring.step(dt: dt, response: heightResponse, dampingRatio: heightDamping) || active
        active = topRadiusSpring.step(dt: dt, response: 0.34, dampingRatio: 0.78) || active
        active = bottomRadiusSpring.step(dt: dt, response: 0.36, dampingRatio: 0.74) || active
        active = jellyOffsetXSpring.step(dt: dt, response: 0.26, dampingRatio: 0.62) || active
        active = jellyDepthSpring.step(dt: dt, response: 0.28, dampingRatio: 0.60) || active

        let isBubblingOut = bubbleAppearSpring.target > 0.5
        let bubbleResponse = isBubblingOut ? 0.40 : (isExpanded ? 0.20 : 0.30)
        let bubbleDamping = isBubblingOut ? 0.66 : (isExpanded ? 0.92 : 0.84)
        active = bubbleAppearSpring.step(
            dt: dt, response: bubbleResponse, dampingRatio: bubbleDamping,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        active = bubbleWidthSpring.step(dt: dt, response: 0.32, dampingRatio: 0.76) || active
        active = bubbleHoverSpring.step(
            dt: dt, response: 0.24, dampingRatio: 0.58,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active

        renderFrame()

        if !active {
            link.isPaused = true
            updateTrackingArea()
            onAnimationSettled?()
        }
    }

    // MARK: - GPU Geometry & Metaball Path Rendering

    private func renderFrame() {
        guard !bounds.isEmpty else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let anchorCenterX = notchCenterInCanvasX > 0 ? notchCenterInCanvasX : bounds.midX
        let centerX = anchorCenterX + CGFloat(jellyOffsetXSpring.value)
        let bodyW = max(baseNotchWidth, CGFloat(widthSpring.value))
        let bodyH = max(baseBarHeight, CGFloat(heightSpring.value + jellyDepthSpring.value))
        let topR = CGFloat(max(4, topRadiusSpring.value))
        let botR = CGFloat(max(6, bottomRadiusSpring.value))

        let bodyRect = CGRect(x: centerX - bodyW / 2, y: 0, width: bodyW, height: bodyH)
        let notchPath = Self.makeNotchPath(in: bodyRect, topRadius: topR, bottomRadius: botR)

        // Expand progress 0...1 drives content fade, shadow, and hairline rim smoothly at 120Hz.
        let maxDeltaH = max(1, expandedHeight - baseBarHeight)
        let expandProgress = min(max(Double(bodyH - baseBarHeight) / Double(maxDeltaH), 0), 1)

        // Compute bottom-centered floating liquid droplet anchored to the notch baseline (never riding
        // down the expanding drawer!). As the drawer pours downward, the metaball bridge merges them
        // and the obsidian island cleanly engulfs the droplet; on collapse, it spits back out at the end.
        let bubbleAppear = CGFloat(max(0, bubbleAppearSpring.value))
        let bubbleScale = CGFloat(max(0.45, (0.55 + 0.45 * min(bubbleAppear, 1.15)) * CGFloat(bubbleHoverSpring.value)))
        let rawBubbleH: CGFloat = 26
        let rawBubbleW = CGFloat(max(Double(rawBubbleH), bubbleWidthSpring.value))
        let bH = rawBubbleH * bubbleScale
        let bW = rawBubbleW * bubbleScale

        let anchorNotchBottomY: CGFloat = isExpanded
            ? baseBarHeight
            : min(bodyRect.maxY, baseBarHeight + 12)
        let startTopY = anchorNotchBottomY - bH * 0.85
        let endTopY = anchorNotchBottomY + 7.0
        let bTopY = startTopY + (endTopY - startTopY) * bubbleAppear
        let bubbleRect = CGRect(x: centerX - bW * 0.5, y: bTopY, width: bW, height: bH)

        // How far the droplet still protrudes below the live island body (0 once engulfed on expand).
        let protrudingBelowIsland = Double(bubbleRect.maxY - bodyRect.maxY)
        let exposedFactor = MotionCurves.smoothstep(edge0: 0.0, edge1: 6.0, x: protrudingBelowIsland)

        if bubbleAppear > 0.015 && protrudingBelowIsland > 0.25 {
            let bubblePath = CGPath(
                roundedRect: bubbleRect,
                cornerWidth: bH * 0.5,
                cornerHeight: bH * 0.5,
                transform: nil
            )
            let liveGap = Double(bubbleRect.minY - bodyRect.maxY)
            if let neckHalfW = MotionCurves.metaballNeckHalfHeight(
                gap: liveGap,
                bubbleHeight: Double(min(bW * 0.72, 74)),
                detachGap: 6.4
            ) {
                bubbleNeckLayer.path = Self.makeVerticalMetaballBridgePath(
                    centerX: centerX,
                    notchBottomY: bodyRect.maxY,
                    bubbleTopY: bubbleRect.minY,
                    bubbleWidth: bW,
                    neckHalfWidth: CGFloat(neckHalfW)
                )
                bubbleNeckLayer.opacity = 1
            } else {
                bubbleNeckLayer.path = nil
                bubbleNeckLayer.opacity = 0
            }

            bubbleBodyLayer.path = bubblePath
            bubbleBodyLayer.opacity = 1
            bubbleShadowLayer.path = bubblePath
            bubbleShadowLayer.opacity = Float(min(1, Double(bubbleAppear) * 1.15) * exposedFactor)
            let detachedFactor = MotionCurves.smoothstep(edge0: 1.5, edge1: 6.5, x: liveGap)
            bubbleRimLayer.path = bubblePath
            bubbleRimLayer.opacity = Float(MotionCurves.smoothstep(edge0: 0.45, edge1: 0.95, x: Double(bubbleAppear)) * detachedFactor * exposedFactor)

            liveBubbleHitRect = (!isExpanded && liveGap > 0) ? bubbleRect.insetBy(dx: -4, dy: -3) : .zero

            let contentAlpha = MotionCurves.smoothstep(edge0: 0.28, edge1: 0.86, x: Double(bubbleAppear)) * exposedFactor
            bubbleHost.isHidden = contentAlpha <= 0.01
            bubbleHost.frame = bubbleRect
            bubbleHost.alphaValue = CGFloat(contentAlpha)
        } else {
            bubbleNeckLayer.path = nil
            bubbleNeckLayer.opacity = 0
            bubbleBodyLayer.path = nil
            bubbleBodyLayer.opacity = 0
            bubbleShadowLayer.path = nil
            bubbleShadowLayer.opacity = 0
            bubbleRimLayer.path = nil
            bubbleRimLayer.opacity = 0
            liveBubbleHitRect = .zero
            bubbleHost.isHidden = true
        }

        islandLayer.path = notchPath
        islandLayer.shadowOpacity = Float(expandProgress * 0.44)

        rimLayer.path = notchPath
        if isDragHovering {
            rimLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
            rimLayer.lineWidth = 1.5
            rimLayer.opacity = 1
        } else {
            rimLayer.strokeColor = NSColor.white.withAlphaComponent(0.11).cgColor
            rimLayer.lineWidth = 0.75
            let externalRim: Float = hasPhysicalNotch ? 0 : 0.55
            rimLayer.opacity = max(externalRim, Float(expandProgress))
        }

        // Subtle grabber bar on external non-notched displays while collapsed.
        if !hasPhysicalNotch && expandProgress < 0.08 {
            externalIndicatorLayer.frame = CGRect(
                x: bodyRect.midX - 15,
                y: baseBarHeight * 0.5 - 1.5,
                width: 30,
                height: 3
            )
            externalIndicatorLayer.opacity = Float(1 - expandProgress * 10)
        } else {
            externalIndicatorLayer.opacity = 0
        }

        // Update clipped SwiftUI drawer content inside the GPU notch silhouette.
        if expandProgress > 0.01 || isExpanded {
            drawerHost.isHidden = false
            let hostFrame = CGRect(
                x: anchorCenterX - expandedWidth * 0.5,
                y: 0,
                width: expandedWidth,
                height: expandedHeight
            )
            if drawerHost.frame != hostFrame {
                drawerHost.frame = hostFrame
            }
            let localMaskRect = bodyRect.offsetBy(dx: -hostFrame.minX, dy: -hostFrame.minY)
            drawerMaskLayer.path = Self.makeNotchPath(in: localMaskRect, topRadius: topR, bottomRadius: botR)

            let contentOpacity = MotionCurves.smoothstep(edge0: 0.20, edge1: 0.76, x: expandProgress)
            drawerHost.alphaValue = CGFloat(contentOpacity)
            if expandProgress >= 0.998 {
                drawerHost.layer?.transform = CATransform3DIdentity
            } else {
                let slideY = CGFloat((1.0 - expandProgress) * -10.0)
                let scale = CGFloat(0.96 + 0.04 * expandProgress)
                var transform = CATransform3DIdentity
                transform = CATransform3DTranslate(transform, expandedWidth * 0.5, 0, 0)
                transform = CATransform3DScale(transform, scale, scale, 1)
                transform = CATransform3DTranslate(transform, -expandedWidth * 0.5, slideY, 0)
                drawerHost.layer?.transform = transform
            }
        } else {
            drawerHost.isHidden = true
        }

        liveNotchHitRect = bodyRect.insetBy(dx: isExpanded ? 0 : -6, dy: isExpanded ? 0 : -4)
        liveNotchHitRect.origin.y = 0

        // Drag sensor strictly covers ONLY the physical notch band while collapsed so Finder drags
        // below the menu bar are never intercepted, while dragging files onto the notch unfurls Shelf.
        if isExpanded {
            dragStripView.isHidden = true
        } else {
            dragStripView.isHidden = false
            let sensorRect = CGRect(
                x: anchorCenterX - (collapsedBaseWidth + 24) * 0.5,
                y: 0,
                width: collapsedBaseWidth + 24,
                height: baseBarHeight + 6
            )
            if dragStripView.frame != sensorRect {
                dragStripView.frame = sensorRect
            }
        }

        CATransaction.commit()
    }

    private static func makeNotchPath(in rect: CGRect, topRadius: CGFloat, bottomRadius: CGFloat) -> CGPath {
        let topR = min(max(0, topRadius), rect.height * 0.45, rect.width * 0.18)
        let botR = min(max(0, bottomRadius), max(0, rect.height - topR), max(0, rect.width * 0.5 - topR))

        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + topR, y: rect.minY + topR),
            control: CGPoint(x: rect.minX + topR, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + topR, y: rect.maxY - botR))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + topR + botR, y: rect.maxY),
            control: CGPoint(x: rect.minX + topR, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - topR - botR, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - topR, y: rect.maxY - botR),
            control: CGPoint(x: rect.maxX - topR, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - topR, y: rect.minY + topR))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - topR, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }

    private static func makeVerticalMetaballBridgePath(
        centerX: CGFloat,
        notchBottomY: CGFloat,
        bubbleTopY: CGFloat,
        bubbleWidth: CGFloat,
        neckHalfWidth: CGFloat
    ) -> CGPath {
        let topY = notchBottomY - 3.0
        let bottomY = bubbleTopY + 7.0
        let pinchY = (notchBottomY + bubbleTopY) * 0.5
        let anchorHalf = min(max(neckHalfWidth + 6.0, bubbleWidth * 0.34), 40.0)
        let clampedNeck = min(neckHalfWidth, anchorHalf * 0.92)

        let path = CGMutablePath()
        path.move(to: CGPoint(x: centerX - anchorHalf, y: topY))
        path.addQuadCurve(
            to: CGPoint(x: centerX - anchorHalf * 0.85, y: bottomY),
            control: CGPoint(x: centerX - clampedNeck, y: pinchY)
        )
        path.addLine(to: CGPoint(x: centerX + anchorHalf * 0.85, y: bottomY))
        path.addQuadCurve(
            to: CGPoint(x: centerX + anchorHalf, y: topY),
            control: CGPoint(x: centerX + clampedNeck, y: pinchY)
        )
        path.closeSubpath()
        return path
    }

    // MARK: - Hit Testing, Jelly Hover Tracking & Clicks

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !liveBubbleHitRect.isEmpty && liveBubbleHitRect.contains(local) {
            return self
        }
        guard liveNotchHitRect.contains(local) else { return nil }
        if isExpanded {
            if local.y > baseBarHeight {
                // NSView.hitTest(_:) expects a point in the receiver's SUPERVIEW coordinates (which IS `self` = `local`).
                return drawerHost.hitTest(local) ?? self
            }
            return self
        }
        if !dragStripView.isHidden && dragStripView.frame.contains(local) {
            return dragStripView
        }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateTrackingArea()
    }

    private func updateTrackingArea() {
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        guard !bounds.isEmpty else { return }
        var trackRect = liveNotchHitRect
        if !liveBubbleHitRect.isEmpty {
            var bubbleTrack = liveBubbleHitRect
            if activeBubbleIsTask {
                // Cushion both sides symmetrically so widening to reveal the hover × never fires a premature mouseExited.
                bubbleTrack = bubbleTrack.insetBy(dx: -14, dy: -2)
            }
            trackRect = trackRect.union(bubbleTrack)
        }
        guard !trackRect.isEmpty else { return }
        let area = NSTrackingArea(
            rect: trackRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
            owner: self
        )
        hoverTrackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHoverPointer(event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoverPointer(event)
    }

    override func mouseExited(with event: NSEvent) {
        let changed = isHoveringNotch || isHoveringBubble || isHoveringBubbleClose || isPressingNotch || isPressingBubble
        isHoveringNotch = false
        isHoveringBubble = false
        isHoveringBubbleClose = false
        isPressingNotch = false
        isPressingBubble = false
        pointerOffsetNormalizedX = 0
        pointerDepthNormalizedY = 0
        controller?.setTaskBubbleHover(hovered: false, closeHovered: false)
        if changed {
            updateSpringTargets()
            wakeAnimation()
        }
    }

    private func isPointInTaskBubbleCloseZone(_ local: CGPoint) -> Bool {
        guard activeBubbleIsTask, !liveBubbleHitRect.isEmpty else { return false }
        let closeRect = CGRect(
            x: liveBubbleHitRect.maxX - 28,
            y: liveBubbleHitRect.minY,
            width: 30,
            height: liveBubbleHitRect.height
        )
        return closeRect.contains(local)
    }

    private func updateHoverPointer(_ event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let inBubble = !liveBubbleHitRect.isEmpty && liveBubbleHitRect.contains(local)
        let inBubbleClose = inBubble && isPointInTaskBubbleCloseZone(local)
        let inNotch = !isExpanded && liveNotchHitRect.contains(local)

        let hoverChanged = (inBubble != isHoveringBubble) || (inBubbleClose != isHoveringBubbleClose)
        isHoveringBubble = inBubble
        isHoveringBubbleClose = inBubbleClose
        isHoveringNotch = inNotch
        if hoverChanged {
            controller?.setTaskBubbleHover(hovered: activeBubbleIsTask && inBubble, closeHovered: activeBubbleIsTask && inBubbleClose)
        }

        if inNotch {
            let anchorCenterX = notchCenterInCanvasX > 0 ? notchCenterInCanvasX : bounds.midX
            let halfW = max(1, baseNotchWidth * 0.5)
            pointerOffsetNormalizedX = min(max(Double((local.x - anchorCenterX) / halfW), -1.2), 1.2)
            pointerDepthNormalizedY = min(max(Double(local.y / (baseBarHeight + 10)), 0), 1)
        } else {
            pointerOffsetNormalizedX = 0
            pointerDepthNormalizedY = 0
        }

        updateSpringTargets()
        wakeAnimation()
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !liveBubbleHitRect.isEmpty && liveBubbleHitRect.contains(local) {
            isPressingBubble = true
            updateSpringTargets()
            wakeAnimation()
            return
        }
        if isExpanded && local.y <= baseBarHeight {
            controller?.collapseNow()
            return
        }
        if !isExpanded && liveNotchHitRect.contains(local) {
            isPressingNotch = true
            updateSpringTargets()
            wakeAnimation()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if !liveBubbleHitRect.isEmpty && liveBubbleHitRect.contains(local) {
            controller?.handleBuddingBubbleClicked(anchorView: bubbleHost, rightClick: true)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if isPressingBubble {
            isPressingBubble = false
            updateSpringTargets()
            wakeAnimation()
            if !liveBubbleHitRect.isEmpty && liveBubbleHitRect.contains(local) {
                if isHoveringBubble && isPointInTaskBubbleCloseZone(local) {
                    controller?.dismissActiveTaskBubble()
                } else {
                    controller?.handleBuddingBubbleClicked(anchorView: bubbleHost, rightClick: false)
                }
            }
            return
        }
        if isPressingNotch {
            isPressingNotch = false
            updateSpringTargets()
            wakeAnimation()
            if !isExpanded && liveNotchHitRect.contains(local) {
                controller?.expand(to: .tray)
            }
        }
    }
}

/// Thin top-only drag-and-drop sensor strictly limited to the physical notch band so Finder drags
/// below the menu bar are never intercepted, while dragging files onto the notch unfurls File Shelf immediately.
private final class NotchDragStripView: NSView {
    private weak var controller: NotchIslandController?

    init(controller: NotchIslandController) {
        self.controller = controller
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL, .png, .tiff, .URL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("NotchDragStripView is created in code") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        superview?.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        superview?.mouseUp(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        superview?.mouseMoved(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        superview?.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        superview?.mouseExited(with: event)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender.draggingPasteboard) else { return [] }
        controller?.handleDragEnteredNotch()
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        controller?.handleDragExitedNotch()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        controller?.handleDragExitedNotch()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { controller?.handleDragExitedNotch() }
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty
        {
            controller?.addDroppedFileURLs(urls)
            return true
        }
        if let image = NSImage(pasteboard: pb) {
            controller?.addDroppedImage(image)
            return true
        }
        return false
    }

    private func canAccept(_ pb: NSPasteboard) -> Bool {
        if controller?.isGridDragging == true { return false }
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        return pb.canReadItem(withDataConformingToTypes: [UTType.png.identifier, UTType.tiff.identifier])
    }
}
