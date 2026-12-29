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
    private var notchRecoilSpring = Spring1D(value: 0)
    private var dropletSquashSpring = Spring1D(value: 0)
    private var liveNotchSurfaceTensionTarget: Double = 0
    private var wasBubbleTethered = false
    /// When clicking to expand while a floating droplet is detached below the notch,
    /// briefly let the droplet kiss & coalesce into the swelling notch belly (~75ms, zero frame-0 jump)
    /// before handing off with continuous downward momentum into the full drawer unfurl.
    private var isCoalescingBeforeExpand = false
    private var coalesceElapsed: CFTimeInterval = 0
    private var coalesceAnchorY: CGFloat = 33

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
        isExpanded
            || heightSpring.value > Double(baseBarHeight) + 10
            || widthSpring.value > Double(collapsedBaseWidth) + 28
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
            if bubbleAppearSpring.value > 0.25 {
                // Capture the exact current notch bottom baseline so the floating droplet
                // never teleports upward on frame 0 when jelly hover releases.
                let liveBottom = max(baseBarHeight, CGFloat(heightSpring.value + jellyDepthSpring.value + notchRecoilSpring.value))
                coalesceAnchorY = min(liveBottom, baseBarHeight + 10.0)
                isCoalescingBeforeExpand = true
                coalesceElapsed = 0
                bubbleAppearSpring.velocity = min(bubbleAppearSpring.velocity, -2.2)
            } else {
                isCoalescingBeforeExpand = false
                coalesceAnchorY = baseBarHeight
            }
        } else if !expanded {
            isCoalescingBeforeExpand = false
            coalesceElapsed = 0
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
            if isCoalescingBeforeExpand {
                // Phase 1 (0..~80ms): Notch swells gently down & wide to kiss the rising droplet
                // so the two black liquid bodies visibly bridge and weld before pouring downward.
                widthSpring.target = Double(collapsedBaseWidth) + 34.0
                heightSpring.target = Double(coalesceAnchorY) + 12.0
                topRadiusSpring.target = 11.5
                bottomRadiusSpring.target = 15.5
            } else {
                widthSpring.target = Double(expandedWidth)
                heightSpring.target = Double(expandedHeight)
                topRadiusSpring.target = 16
                bottomRadiusSpring.target = 25
            }
            jellyOffsetXSpring.target = 0
            jellyDepthSpring.target = 0
            bubbleAppearSpring.target = 0
            bubbleHoverSpring.target = 1
            notchRecoilSpring.target = 0
            dropletSquashSpring.target = 0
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

            // Wait until the collapsing drawer finishes tucking cleanly back into the physical notch
            // so the user witnesses the complete time-reversed coalescence: dome bulge -> wet fillet
            // -> hourglass capillary neck -> clean snap-off -> soft liquid wobble!
            let drawerBackInNotch = heightSpring.value <= Double(baseBarHeight) + 3.5
                && widthSpring.value <= Double(collapsedBaseWidth) + 26.0
            let shouldShowBubbleNow = hasActiveBubble && drawerBackInNotch
            bubbleAppearSpring.target = shouldShowBubbleNow ? 1.0 : 0.0
            let hoverCloseExtra: Double = (activeBubbleIsTask && isHoveringBubble) ? 22.0 : 0.0
            bubbleWidthSpring.target = Double(targetBubbleWidth) + hoverCloseExtra
            let bubbleScale: Double = isPressingBubble ? 0.94 : (isHoveringBubble ? 1.04 : 1.0)
            bubbleHoverSpring.target = shouldShowBubbleNow ? bubbleScale : 1.0
            notchRecoilSpring.target = liveNotchSurfaceTensionTarget
            dropletSquashSpring.target = 0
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
        isCoalescingBeforeExpand = false
        coalesceElapsed = 0
        widthSpring.snap(to: widthSpring.target)
        heightSpring.snap(to: heightSpring.target)
        topRadiusSpring.snap(to: topRadiusSpring.target)
        bottomRadiusSpring.snap(to: bottomRadiusSpring.target)
        jellyOffsetXSpring.snap(to: jellyOffsetXSpring.target)
        jellyDepthSpring.snap(to: jellyDepthSpring.target)
        bubbleAppearSpring.snap(to: bubbleAppearSpring.target)
        bubbleWidthSpring.snap(to: bubbleWidthSpring.target)
        bubbleHoverSpring.snap(to: bubbleHoverSpring.target)
        notchRecoilSpring.snap(to: 0)
        dropletSquashSpring.snap(to: 0)
        liveNotchSurfaceTensionTarget = 0
        wasBubbleTethered = false
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let rawDt = lastFrameTimestamp > 0 ? (now - lastFrameTimestamp) : (link.targetTimestamp - link.timestamp)
        lastFrameTimestamp = now
        let dt = rawDt > 0 ? rawDt : (1.0 / 120.0)

        if isCoalescingBeforeExpand {
            coalesceElapsed += dt
            // Hand off seamlessly into the full drawer unfurl as soon as the droplet has welded
            // into the swelling notch belly (~75–90ms), preserving full downward momentum.
            if !isExpanded || bubbleAppearSpring.value <= 0.42 || coalesceElapsed >= 0.095 {
                isCoalescingBeforeExpand = false
            }
        }

        updateSpringTargets()

        // Asymmetric physics profiles tuned for tactile jelly hover, liquid coalescence, & elastic unfurl:
        let widthResponse: Double
        let widthDamping: Double
        let heightResponse: Double
        let heightDamping: Double

        if isCoalescingBeforeExpand {
            // Soft liquid swell reaching down to meet the rising droplet on frame 1.
            heightResponse = 0.28
            heightDamping = 0.78
            widthResponse = 0.32
            widthDamping = 0.80
        } else if isExpanded {
            // Unfurl: height leads slightly ahead of width so black obsidian pours DOWN out of the notch,
            // with ~4.5% subtle elastic peak overshoot before settling smoothly back.
            heightResponse = 0.37
            heightDamping = 0.70
            widthResponse = 0.43
            widthDamping = 0.72
        } else if heightSpring.value > Double(baseBarHeight) + 14 {
            // Collapsing back UP into the notch: crisp & clean tuck with gentle finish.
            widthResponse = 0.27
            widthDamping = 0.87
            heightResponse = 0.30
            heightDamping = 0.86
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
        // Spit-out (0.45 / 0.64) gives a lush organic emergence + necking + soft post-snap settle;
        // Expand merge (0.29 / 0.90) pulls the droplet briskly across the capillary bridge into the belly;
        // Collapsed dismiss (0.37 / 0.86) plays as the exact time-reverse of spit-out.
        let bubbleResponse = isBubblingOut ? 0.45 : (isExpanded ? 0.29 : 0.37)
        let bubbleDamping = isBubblingOut ? 0.64 : (isExpanded ? 0.90 : 0.86)
        active = bubbleAppearSpring.step(
            dt: dt, response: bubbleResponse, dampingRatio: bubbleDamping,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        active = bubbleWidthSpring.step(dt: dt, response: 0.32, dampingRatio: 0.76) || active
        active = bubbleHoverSpring.step(
            dt: dt, response: 0.24, dampingRatio: 0.58,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        active = notchRecoilSpring.step(
            dt: dt, response: 0.25, dampingRatio: 0.48,
            positionEpsilon: 0.02, velocityEpsilon: 0.1
        ) || active
        active = dropletSquashSpring.step(
            dt: dt, response: 0.28, dampingRatio: 0.46,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        if isCoalescingBeforeExpand {
            active = true
        }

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
        let recoilDelta = isExpanded ? 0.0 : max(-2.2, min(2.8, notchRecoilSpring.value))
        let bodyH = max(baseBarHeight, CGFloat(heightSpring.value + jellyDepthSpring.value + recoilDelta))
        let topR = CGFloat(max(4, topRadiusSpring.value))
        let botR = CGFloat(max(6, bottomRadiusSpring.value))

        let bodyRect = CGRect(x: centerX - bodyW / 2, y: 0, width: bodyW, height: bodyH)
        let notchPath = Self.makeNotchPath(in: bodyRect, topRadius: topR, bottomRadius: botR)
        let notchFlatHalf = max(24.0, Double(bodyW * 0.5 - topR - botR))

        // Expand progress 0...1 drives content fade, shadow, and hairline rim smoothly at 120Hz.
        let maxDeltaH = max(1, expandedHeight - baseBarHeight)
        let expandProgress = min(max(Double(bodyH - baseBarHeight) / Double(maxDeltaH), 0), 1)

        // Bottom-centered liquid droplet physics:
        // - Starts fully hidden inside the notch (`startTopY = anchor - rawBubbleH`) so protrusion grows
        //   smoothly from 0pt with zero pop.
        // - During coalescence before expand, anchors at `coalesceAnchorY` so releasing jelly hover
        //   never teleports the droplet upward on frame 0.
        // - While tethered by the capillary bridge, surface tension pulls the droplet slightly taller
        //   (prolate) and bows the notch gently downward; on pinch-off snap, both recoil elastically!
        let bubbleAppear = CGFloat(max(0, bubbleAppearSpring.value))
        let clampedAppear = Double(min(max(bubbleAppear, 0), 1))
        let rawBubbleH: CGFloat = 26
        let rawBubbleW = CGFloat(max(Double(rawBubbleH), bubbleWidthSpring.value))
        let hoverScale = CGFloat(bubbleHoverSpring.value)

        // Emerging bud starts as a compact organic liquid bead (`0.56x` width, `0.84x` height)
        // and expands gracefully into the full capsule as it pulls down — and draws inward on merge.
        let emergeEase = MotionCurves.smoothstep(edge0: 0.0, edge1: 0.82, x: clampedAppear)
        let baseH = rawBubbleH * CGFloat(0.84 + 0.16 * emergeEase) * hoverScale
        let baseW = max(baseH, rawBubbleW * CGFloat(0.56 + 0.44 * emergeEase) * hoverScale)

        let anchorNotchBottomY: CGFloat = isExpanded
            ? coalesceAnchorY
            : min(bodyRect.maxY, baseBarHeight + 10.0)
        let startTopY = anchorNotchBottomY - baseH
        let endTopY = anchorNotchBottomY + 8.5
        let rawTopY = startTopY + (endTopY - startTopY) * bubbleAppear
        let rawGap = Double(rawTopY - bodyRect.maxY)
        let detachGap = 8.0

        // Evaluate capillary bridge first so its surface tension drives real-time liquid squash & stretch.
        let preBridge = LiquidBridgeProfile.compute(
            gap: rawGap,
            bubbleWidth: Double(baseW),
            bubbleHeight: Double(baseH),
            notchFlatHalf: notchFlatHalf,
            detachGap: detachGap
        )
        let tension = preBridge?.tension ?? 0.0

        // Volume-conserving liquid deformation:
        // - Positive `stretch` = prolate (taller, narrower) while stretched by capillary tether
        // - Negative `stretch` = oblate (wider, flatter) during elastic post-snap wobble
        let velocityStretch = max(-0.04, min(0.04, bubbleAppearSpring.velocity * 0.012))
        let prolateBias = (preBridge != nil && !preBridge!.isSubmerged) ? (0.075 * tension) : (0.03 * tension)
        let squash = max(-0.10, min(0.12, prolateBias + dropletSquashSpring.value + velocityStretch))
        let stretchY = CGFloat(1.0 + squash)
        let stretchX = CGFloat(1.0 / sqrt(max(0.82, 1.0 + squash)))

        let bH = baseH * stretchY
        let bW = max(bH, baseW * stretchX)
        // Keep the top contact surface aligned with `rawTopY` when prolate so neck gap stays smooth.
        let bTopY = rawTopY - (bH - baseH) * (preBridge != nil ? 0.25 : 0.5)
        let bubbleRect = CGRect(x: centerX - bW * 0.5, y: bTopY, width: bW, height: bH)

        // How far the droplet still protrudes below the live island body (0 once engulfed on expand).
        let protrudingBelowIsland = Double(bubbleRect.maxY - bodyRect.maxY)
        let exposedFactor = MotionCurves.smoothstep(edge0: 0.0, edge1: 6.0, x: protrudingBelowIsland)
        let liveGap = Double(bubbleRect.minY - bodyRect.maxY)

        if bubbleAppear > 0.012 && protrudingBelowIsland > 0.35 {
            let bridge = LiquidBridgeProfile.compute(
                gap: liveGap,
                bubbleWidth: Double(bW),
                bubbleHeight: Double(bH),
                notchFlatHalf: notchFlatHalf,
                detachGap: detachGap
            )

            // Detect exact capillary pinch-off (spit-out snap) & kiss (merge contact) transitions
            // to inject subtle, physical surface-tension recoil impulses into both liquid bodies.
            let isTetheredNow = bridge != nil && liveGap > -10.0
            if wasBubbleTethered && !isTetheredNow && liveGap >= detachGap && bubbleAppearSpring.velocity > 0.05 {
                // Capillary thread just snapped! Notch bottom snaps flat upward; freed droplet recoils oblate.
                notchRecoilSpring.velocity -= 26.0
                dropletSquashSpring.velocity -= 1.35
            } else if !wasBubbleTethered && isTetheredNow && liveGap > 0 && bubbleAppearSpring.velocity < -0.05 {
                // Approaching droplet just kissed the notch! Notch tugs gently downward; droplet reaches up.
                notchRecoilSpring.velocity += 18.0
                dropletSquashSpring.velocity += 0.95
            }
            wasBubbleTethered = isTetheredNow

            let bubblePath = CGPath(
                roundedRect: bubbleRect,
                cornerWidth: bH * 0.5,
                cornerHeight: bH * 0.5,
                transform: nil
            )

            if let bridge {
                // While tethered, surface tension gently pulls the collapsed notch bottom downward (~1.5pt).
                liveNotchSurfaceTensionTarget = (!isExpanded && !bridge.isSubmerged) ? (1.5 * bridge.tension) : 0
                bubbleNeckLayer.path = Self.makeLiquidBridgePath(
                    centerX: centerX,
                    notchBottomY: bodyRect.maxY,
                    bubbleRect: bubbleRect,
                    profile: bridge
                )
                bubbleNeckLayer.opacity = Float(bridge.opacity)
            } else {
                liveNotchSurfaceTensionTarget = 0
                bubbleNeckLayer.path = nil
                bubbleNeckLayer.opacity = 0
            }

            bubbleBodyLayer.path = bubblePath
            bubbleBodyLayer.opacity = 1
            bubbleShadowLayer.path = bubblePath
            bubbleShadowLayer.opacity = Float(min(1, Double(bubbleAppear) * 1.1) * exposedFactor)

            // Only reveal the hairline glass rim AFTER the capillary neck breaks so no stroke
            // ever cuts visibly across the black liquid bridge while the two droplets are joined.
            let detachedRimFactor = MotionCurves.smoothstep(edge0: detachGap - 1.2, edge1: detachGap + 0.6, x: liveGap)
            bubbleRimLayer.path = bubblePath
            bubbleRimLayer.opacity = Float(MotionCurves.smoothstep(edge0: 0.55, edge1: 0.98, x: clampedAppear) * detachedRimFactor * exposedFactor)

            liveBubbleHitRect = (!isExpanded && liveGap > 0) ? bubbleRect.insetBy(dx: -4, dy: -3) : .zero

            // Keep pure black obsidian ink during liquid dome/neck morphing; bloom content cleanly once detached.
            let contentAlpha = MotionCurves.smoothstep(edge0: 0.52, edge1: 0.95, x: clampedAppear) * exposedFactor
            bubbleHost.isHidden = contentAlpha <= 0.01
            bubbleHost.frame = bubbleRect
            bubbleHost.alphaValue = CGFloat(contentAlpha)
        } else {
            wasBubbleTethered = false
            liveNotchSurfaceTensionTarget = 0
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

    /// Renders an exact G¹/C¹-continuous liquid bridge between the flat notch bottom and the droplet:
    /// - Submerged (`isSubmerged == true`): silky concave wet fillets sweeping horizontally off the notch
    ///   bottom and landing strictly tangent onto the droplet's rounded shoulders (zero V-corners).
    /// - Separating/approaching (`isSubmerged == false`): dual C¹ cubic Bézier capillary hourglass with
    ///   horizontal tangent at the notch, vertical tangent at the pinch waist, and exact perimeter
    ///   tangent (flat top OR circular shoulder) at the droplet.
    private static func makeLiquidBridgePath(
        centerX: CGFloat,
        notchBottomY: CGFloat,
        bubbleRect: CGRect,
        profile: LiquidBridgeProfile
    ) -> CGPath {
        let yTop = notchBottomY
        let xTop = CGFloat(profile.xTop)
        let xWaist = CGFloat(profile.xWaist)
        let yWaist = yTop + CGFloat(profile.yWaistOffset)
        let xAttach = CGFloat(profile.xAttach)
        let yAttach = yTop + CGFloat(profile.yAttachOffset)
        let tx = CGFloat(profile.attachTangentX)
        let ty = CGFloat(profile.attachTangentY)

        let path = CGMutablePath()
        // Tuck 3pt into the notch interior so Retina antialiasing never leaves a subpixel hairline seam.
        path.move(to: CGPoint(x: centerX - xTop, y: yTop - 3.0))
        path.addLine(to: CGPoint(x: centerX - xTop, y: yTop))

        if profile.isSubmerged {
            // Left & right concave wet fillets: P0 -> P2 (symmetric across centerX).
            // On the right side, clockwise droplet tangent is `(tx, ty)`, so the backward handle
            // leaving P2 toward P0 goes along `(-tx, -ty)`, giving unsigned radial offset `xAttach - tx * hLen`.
            let dy = max(0.5, yAttach - yTop)
            let dx = max(2.0, xTop - xAttach)
            let c1x = xTop - dx * 0.56
            let hLen = min(dy / max(0.35, ty) * 0.62, dx * 0.85)
            let c2x = min(xTop, max(0, xAttach - tx * hLen))
            let c2y = max(yTop + 0.25, yAttach - ty * hLen)

            path.addCurve(
                to: CGPoint(x: centerX - xAttach, y: yAttach),
                control1: CGPoint(x: centerX - c1x, y: yTop),
                control2: CGPoint(x: centerX - c2x, y: c2y)
            )
            // Convex capsule interior chord between P2_L and P2_R
            path.addLine(to: CGPoint(x: centerX + xAttach, y: yAttach))
            // Right concave wet fillet: P2_R -> P0_R
            path.addCurve(
                to: CGPoint(x: centerX + xTop, y: yTop),
                control1: CGPoint(x: centerX + c2x, y: c2y),
                control2: CGPoint(x: centerX + c1x, y: yTop)
            )
        } else {
            // Upper half (notch -> waist): horizontal at yTop, vertical at waist.
            let topDx = max(1.0, xTop - xWaist)
            let topDy = max(0.5, yWaist - yTop)
            let c1aX = xTop - topDx * 0.58
            let c1bY = yWaist - topDy * 0.52

            // Lower half (waist -> droplet surface): vertical at waist, exact pill tangent at P2.
            let botDx = max(0.5, xAttach - xWaist)
            let botDy = max(0.5, yAttach - yWaist)
            let c2aY = yWaist + botDy * 0.52

            let c2bX: CGFloat
            let c2bY: CGFloat
            if ty < 0.01 {
                // Attached on the pill's horizontal flat top
                c2bX = xAttach - botDx * 0.58
                c2bY = yAttach
            } else {
                // Attached on the pill's curved circular shoulder: point backward along `-T = (-tx, -ty)`
                let rawLen = hypot(botDx, botDy) * 0.52
                let maxByX = botDx / max(0.2, tx) * 0.76
                let maxByY = botDy / max(0.2, ty) * 0.76
                let h = min(rawLen, maxByX, maxByY)
                c2bX = xAttach - tx * h
                c2bY = yAttach - ty * h
            }

            // Left side descending: P0_L -> Pm_L -> P2_L
            path.addCurve(
                to: CGPoint(x: centerX - xWaist, y: yWaist),
                control1: CGPoint(x: centerX - c1aX, y: yTop),
                control2: CGPoint(x: centerX - xWaist, y: c1bY)
            )
            path.addCurve(
                to: CGPoint(x: centerX - xAttach, y: yAttach),
                control1: CGPoint(x: centerX - xWaist, y: c2aY),
                control2: CGPoint(x: centerX - c2bX, y: c2bY)
            )

            // Tuck 2.5pt inside the droplet when attached near its flat top to eliminate any seam.
            if yAttach < bubbleRect.minY + 2.5 {
                let innerX = max(0, xAttach - 1.5)
                let innerY = min(bubbleRect.midY, yAttach + 2.5)
                path.addLine(to: CGPoint(x: centerX - innerX, y: innerY))
                path.addLine(to: CGPoint(x: centerX + innerX, y: innerY))
                path.addLine(to: CGPoint(x: centerX + xAttach, y: yAttach))
            } else {
                path.addLine(to: CGPoint(x: centerX + xAttach, y: yAttach))
            }

            // Right side ascending: P2_R -> Pm_R -> P0_R
            path.addCurve(
                to: CGPoint(x: centerX + xWaist, y: yWaist),
                control1: CGPoint(x: centerX + c2bX, y: c2bY),
                control2: CGPoint(x: centerX + xWaist, y: c2aY)
            )
            path.addCurve(
                to: CGPoint(x: centerX + xTop, y: yTop),
                control1: CGPoint(x: centerX + xWaist, y: c1bY),
                control2: CGPoint(x: centerX + c1aX, y: yTop)
            )
        }

        path.addLine(to: CGPoint(x: centerX + xTop, y: yTop - 3.0))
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
