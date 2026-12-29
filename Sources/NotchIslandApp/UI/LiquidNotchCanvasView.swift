import AppKit
import NotchIslandDomain
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

/// High-refresh (120Hz ProMotion `CADisplayLink`) GPU-backed renderer for the obsidian Notch Island:
/// - Jelly hover feedback with cursor-coupled magnetic micro-squish (no auto-expand)
/// - Click-to-unfurl top-to-bottom spring animation with subtle peak elastic overshoot & settle
/// - Bottom floating liquid bubbles driven by a zero-allocation C² `sminCubic` Signed Distance Field
///   so merge (expand/dismiss) and spit-out (collapse/appear) are pure mathematical time-reversals
/// - Zero `NSWindow` frame resizing during transitions so zero frames are ever dropped
final class LiquidNotchCanvasView: NSView {
    private weak var controller: NotchIslandController?
    private let drawerHost: NSHostingView<NotchDrawerContentView>
    private let bubbleHost: NSHostingView<BuddingBubbleContentView>
    private let dragStripView: NotchDragStripView

    private enum BubbleOpticalStyle: Equatable {
        case neutral
        case unread
        case taskAttention
        case taskFailed
        case taskCompleted
    }

    private let islandAmbientGlowLayer = CAShapeLayer()
    private let islandLayer = CAShapeLayer()
    private let rimGradientLayer = CAGradientLayer()
    private let rimMaskLayer = CAShapeLayer()
    private let detachedBubbleGlowLayer = CAShapeLayer()
    private let detachedBubbleLayer = CAShapeLayer()
    private let detachedBubbleRimGradientLayer = CAGradientLayer()
    private let detachedBubbleRimMaskLayer = CAShapeLayer()
    private let drawerMaskLayer = CAShapeLayer()
    private let externalIndicatorLayer = CALayer()
    private let liquidSolver = LiquidFieldSolver()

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
    private var dropletSquashSpring = Spring1D(value: 0)
    private var wasLiquidConnected = false
    /// Anchors the merging droplet at the exact notch bottom captured on click so releasing
    /// jelly hover never teleports the floating droplet upward on frame 0.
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
    private var activeBubbleOpticalStyle: BubbleOpticalStyle = .neutral
    private var appliedBubbleOpticalStyle: BubbleOpticalStyle?
    private var appliedRimDragHover: Bool?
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
        // Subtle luminous ambient lift behind the expanded island so obsidian drawers stay cleanly
        // separated above pure-black/dark-mode apps (completely invisible against light windows).
        islandAmbientGlowLayer.fillColor = NSColor.black.cgColor
        islandAmbientGlowLayer.shadowColor = NSColor.white.cgColor
        islandAmbientGlowLayer.shadowOpacity = 0
        islandAmbientGlowLayer.shadowRadius = 11
        islandAmbientGlowLayer.shadowOffset = .zero
        layer?.addSublayer(islandAmbientGlowLayer)

        // Unified obsidian island layer (carries both the notch and the merged liquid droplet
        // as ONE single CGPath while connected — zero seams, zero internal shadow or rim cuts).
        islandLayer.fillColor = NSColor.black.cgColor
        islandLayer.shadowColor = NSColor.black.cgColor
        islandLayer.shadowOpacity = 0
        islandLayer.shadowRadius = 18
        islandLayer.shadowOffset = CGSize(width: 0, height: -6)
        layer?.addSublayer(islandLayer)

        // Subtle semantic/moonlight halo directly behind the detached floating droplet so black
        // bubbles pop effortlessly off dark IDE/terminal titlebars while staying crisp on white.
        detachedBubbleGlowLayer.fillColor = NSColor.black.cgColor
        detachedBubbleGlowLayer.shadowColor = NSColor.white.cgColor
        detachedBubbleGlowLayer.shadowOpacity = 0
        detachedBubbleGlowLayer.shadowRadius = 8
        detachedBubbleGlowLayer.shadowOffset = .zero
        layer?.addSublayer(detachedBubbleGlowLayer)

        // Populated ONLY once the C² SDF saddle physically splits the droplet into a separate loop.
        detachedBubbleLayer.fillColor = NSColor.black.cgColor
        detachedBubbleLayer.shadowColor = NSColor.black.cgColor
        detachedBubbleLayer.shadowOpacity = 0
        detachedBubbleLayer.shadowRadius = 7
        detachedBubbleLayer.shadowOffset = CGSize(width: 0, height: -3)
        layer?.addSublayer(detachedBubbleLayer)

        // Top-lit directional 1.15pt specular glass rim on the detached droplet.
        // Note: `LiquidNotchCanvasView` has `isFlipped = true`, so its backing layer already sets
        // `isGeometryFlipped = true` for sublayers; leave `isGeometryFlipped` default on gradient/mask
        // layers so `(0.5, 0)` maps to TOP and `(0.5, 1)` maps to BOTTOM without double-flipping.
        detachedBubbleRimMaskLayer.fillColor = nil
        detachedBubbleRimMaskLayer.strokeColor = NSColor.white.cgColor
        detachedBubbleRimMaskLayer.lineWidth = 1.15

        detachedBubbleRimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        detachedBubbleRimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        detachedBubbleRimGradientLayer.locations = [0.0, 0.45, 1.0]
        detachedBubbleRimGradientLayer.mask = detachedBubbleRimMaskLayer
        detachedBubbleRimGradientLayer.opacity = 0
        detachedBubbleRimGradientLayer.isHidden = true
        layer?.addSublayer(detachedBubbleRimGradientLayer)

        // Vertical gradient glass bezel for the expanded island: 0 alpha at the top hardware bezel
        // transitioning to a crisp luminous keyline along the lower sides and bottom curve.
        rimMaskLayer.fillColor = nil
        rimMaskLayer.strokeColor = NSColor.white.cgColor
        rimMaskLayer.lineWidth = 1.15

        rimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        rimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        rimGradientLayer.locations = [0.0, 0.14, 0.52, 1.0]
        rimGradientLayer.mask = rimMaskLayer
        rimGradientLayer.opacity = 0
        rimGradientLayer.isHidden = true
        layer?.addSublayer(rimGradientLayer)

        externalIndicatorLayer.backgroundColor = NSColor.white.withAlphaComponent(0.28).cgColor
        externalIndicatorLayer.cornerRadius = 1.5
        externalIndicatorLayer.opacity = 0
        layer?.addSublayer(externalIndicatorLayer)
    }

    private func applyBubbleOpticalStyleIfNeeded(_ style: BubbleOpticalStyle) {
        guard appliedBubbleOpticalStyle != style else { return }
        appliedBubbleOpticalStyle = style

        switch style {
        case .taskCompleted:
            detachedBubbleGlowLayer.shadowColor = NSColor(srgbRed: 0.19, green: 0.85, blue: 0.36, alpha: 1).cgColor
            detachedBubbleGlowLayer.shadowRadius = 9.5
            detachedBubbleRimGradientLayer.colors = [
                NSColor(srgbRed: 0.82, green: 1.0, blue: 0.88, alpha: 0.52).cgColor,
                NSColor(srgbRed: 0.35, green: 0.91, blue: 0.51, alpha: 0.36).cgColor,
                NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.28).cgColor
            ]
        case .taskAttention:
            detachedBubbleGlowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.64, blue: 0.08, alpha: 1).cgColor
            detachedBubbleGlowLayer.shadowRadius = 10.0
            detachedBubbleRimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.92, blue: 0.78, alpha: 0.56).cgColor,
                NSColor(srgbRed: 1.0, green: 0.68, blue: 0.18, alpha: 0.40).cgColor,
                NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 0.30).cgColor
            ]
        case .taskFailed:
            detachedBubbleGlowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.29, blue: 0.25, alpha: 1).cgColor
            detachedBubbleGlowLayer.shadowRadius = 10.0
            detachedBubbleRimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.84, blue: 0.82, alpha: 0.54).cgColor,
                NSColor(srgbRed: 1.0, green: 0.38, blue: 0.34, alpha: 0.40).cgColor,
                NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.30).cgColor
            ]
        case .unread:
            detachedBubbleGlowLayer.shadowColor = NSColor.white.cgColor
            detachedBubbleGlowLayer.shadowRadius = 7.0
            detachedBubbleRimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.48).cgColor,
                NSColor.white.withAlphaComponent(0.28).cgColor,
                NSColor.white.withAlphaComponent(0.18).cgColor
            ]
        case .neutral:
            detachedBubbleGlowLayer.shadowColor = NSColor.white.cgColor
            detachedBubbleGlowLayer.shadowRadius = 6.5
            detachedBubbleRimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.46).cgColor,
                NSColor.white.withAlphaComponent(0.26).cgColor,
                NSColor.white.withAlphaComponent(0.16).cgColor
            ]
        }
    }

    private func bubbleGlowPeakOpacity(for style: BubbleOpticalStyle) -> Double {
        switch style {
        case .taskCompleted: 0.36
        case .taskAttention: 0.42
        case .taskFailed: 0.40
        case .unread: 0.20
        case .neutral: 0.18
        }
    }

    private func applyDrawerRimStyleIfNeeded(dragHovering: Bool) {
        guard appliedRimDragHover != dragHovering else { return }
        appliedRimDragHover = dragHovering
        if dragHovering {
            rimMaskLayer.lineWidth = 1.6
            let accent = NSColor.controlAccentColor
            rimGradientLayer.colors = [
                accent.withAlphaComponent(0.0).cgColor,
                accent.withAlphaComponent(0.75).cgColor,
                accent.withAlphaComponent(0.85).cgColor,
                accent.withAlphaComponent(0.92).cgColor
            ]
        } else {
            rimMaskLayer.lineWidth = 1.15
            rimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.0).cgColor,
                NSColor.white.withAlphaComponent(0.22).cgColor,
                NSColor.white.withAlphaComponent(0.28).cgColor,
                NSColor.white.withAlphaComponent(0.35).cgColor
            ]
        }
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
            if bubbleAppearSpring.value > 0.20 {
                // Capture the exact current notch bottom baseline so the floating droplet
                // never teleports upward on frame 0 when jelly hover releases.
                let liveBottom = max(baseBarHeight, CGFloat(heightSpring.value + jellyDepthSpring.value))
                coalesceAnchorY = min(liveBottom, baseBarHeight + 10.0)
                bubbleAppearSpring.velocity = min(bubbleAppearSpring.velocity, -2.5)
            } else {
                coalesceAnchorY = baseBarHeight
            }
        }

        if let bubble, !expanded {
            hasActiveBubble = true
            switch bubble {
            case .hud:
                activeBubbleIsTask = false
                activeBubbleOpticalStyle = .neutral
                targetBubbleWidth = 122
            case .task(let summary):
                activeBubbleIsTask = true
                switch summary.leadTask.status {
                case .needsAttention: activeBubbleOpticalStyle = .taskAttention
                case .failed: activeBubbleOpticalStyle = .taskFailed
                case .completed: activeBubbleOpticalStyle = .taskCompleted
                case .running: activeBubbleOpticalStyle = .neutral
                }
                let chars = summary.compactText.count
                targetBubbleWidth = min(132, max(88, CGFloat(chars) * 11 + 36))
            case .unread(let summary):
                activeBubbleIsTask = false
                activeBubbleOpticalStyle = .unread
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
            // so the user witnesses the complete time-reversed spit-out from a pure obsidian notch.
            let drawerBackInNotch = heightSpring.value <= Double(baseBarHeight) + 3.0
                && widthSpring.value <= Double(collapsedBaseWidth) + 20.0
            let shouldShowBubbleNow = hasActiveBubble && drawerBackInNotch
            bubbleAppearSpring.target = shouldShowBubbleNow ? 1.0 : 0.0
            let hoverCloseExtra: Double = (activeBubbleIsTask && isHoveringBubble) ? 22.0 : 0.0
            bubbleWidthSpring.target = Double(targetBubbleWidth) + hoverCloseExtra
            let bubbleScale: Double = isPressingBubble ? 0.94 : (isHoveringBubble ? 1.04 : 1.0)
            bubbleHoverSpring.target = shouldShowBubbleNow ? bubbleScale : 1.0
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
        widthSpring.snap(to: widthSpring.target)
        heightSpring.snap(to: heightSpring.target)
        topRadiusSpring.snap(to: topRadiusSpring.target)
        bottomRadiusSpring.snap(to: bottomRadiusSpring.target)
        jellyOffsetXSpring.snap(to: jellyOffsetXSpring.target)
        jellyDepthSpring.snap(to: jellyDepthSpring.target)
        bubbleAppearSpring.snap(to: bubbleAppearSpring.target)
        bubbleWidthSpring.snap(to: bubbleWidthSpring.target)
        bubbleHoverSpring.snap(to: bubbleHoverSpring.target)
        dropletSquashSpring.snap(to: 0)
        wasLiquidConnected = false
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let rawDt = lastFrameTimestamp > 0 ? (now - lastFrameTimestamp) : (link.targetTimestamp - link.timestamp)
        lastFrameTimestamp = now
        let dt = rawDt > 0 ? rawDt : (1.0 / 120.0)

        updateSpringTargets()

        // Asymmetric physics profiles tuned for tactile jelly hover & continuous top-to-bottom elastic unfurl
        // (zero two-stage target hitch — the C² SDF seamlessly swallows a merging droplet in one fluid motion):
        let widthResponse: Double
        let widthDamping: Double
        let heightResponse: Double
        let heightDamping: Double

        if isExpanded {
            // While an active droplet is still fusing into the descending wave, soften height response
            // slightly (0.41 -> 0.37) so the C² liquid bridge visibly forms & melts with zero pause.
            let mergingBubble = bubbleAppearSpring.value > 0.25 && heightSpring.value < Double(coalesceAnchorY) + 34.0
            heightResponse = mergingBubble ? 0.41 : 0.37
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
        // Spit-out (0.48 / 0.68): organic central bead emergence -> C² necking -> soft settle;
        // Expand merge (0.30 / 0.90): brisk magnetic pull into the descending obsidian wave;
        // Collapsed dismiss (0.42 / 0.86): exact time-reversed merge back into the flat notch.
        let bubbleResponse = isBubblingOut ? 0.48 : (isExpanded ? 0.30 : 0.42)
        let bubbleDamping = isBubblingOut ? 0.68 : (isExpanded ? 0.90 : 0.86)
        active = bubbleAppearSpring.step(
            dt: dt, response: bubbleResponse, dampingRatio: bubbleDamping,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        active = bubbleWidthSpring.step(dt: dt, response: 0.32, dampingRatio: 0.76) || active
        active = bubbleHoverSpring.step(
            dt: dt, response: 0.24, dampingRatio: 0.58,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        active = dropletSquashSpring.step(
            dt: dt, response: 0.26, dampingRatio: 0.48,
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
        let pureNotchPath = Self.makeNotchPath(in: bodyRect, topRadius: topR, bottomRadius: botR)

        // Expand progress 0...1 drives drawer content fade, shadow, and hairline rim smoothly at 120Hz.
        let maxDeltaH = max(1, expandedHeight - baseBarHeight)
        let expandProgress = min(max(Double(bodyH - baseBarHeight) / Double(maxDeltaH), 0), 1)

        // Bottom-centered C² liquid droplet state:
        // - Emerges as a genuine rounded black liquid bead (`bW == bH`) while swelling out of the notch
        //   and stretching through the capillary neck, then blooms smoothly outward into the full pill
        //   width once detached. Merge plays the exact mathematical time-reversal!
        let bubbleAppear = CGFloat(max(0, bubbleAppearSpring.value))
        let clampedAppear = Double(min(max(bubbleAppear, 0), 1))
        let targetFullH: CGFloat = 26
        let targetFullW = CGFloat(max(Double(targetFullH), bubbleWidthSpring.value))
        let hoverScale = CGFloat(bubbleHoverSpring.value)

        let baseH = CGFloat(22.0 + 4.0 * MotionCurves.smoothstep(edge0: 0.10, edge1: 0.82, x: clampedAppear)) * hoverScale
        let widthBloom = MotionCurves.smoothstep(edge0: 0.58, edge1: 0.98, x: clampedAppear)
        let baseW = (baseH + (targetFullW * hoverScale - baseH) * CGFloat(widthBloom))

        // Subtle volume-conserving liquid recoil wobble immediately after capillary pinch-off.
        let squash = max(-0.08, min(0.08, dropletSquashSpring.value))
        let bH = baseH * CGFloat(1.0 + squash)
        let bW = max(bH, baseW * CGFloat(1.0 / sqrt(max(0.85, 1.0 + squash))))

        let anchorNotchBottomY: CGFloat = isExpanded
            ? coalesceAnchorY
            : min(bodyRect.maxY, baseBarHeight + 10.0)
        let startTopY = anchorNotchBottomY - bH * 0.92
        let endTopY = anchorNotchBottomY + 8.5
        let bTopY = startTopY + (endTopY - startTopY) * bubbleAppear
        let bubbleRect = CGRect(x: centerX - bW * 0.5, y: bTopY, width: bW, height: bH)

        let protrudingBelowIsland = Double(bubbleRect.maxY - bodyRect.maxY)
        let exposedFactor = MotionCurves.smoothstep(edge0: 0.0, edge1: 5.0, x: protrudingBelowIsland)
        let liveGap = Double(bubbleRect.minY - bodyRect.maxY)
        let bubbleVisible = bubbleAppear > 0.015 && protrudingBelowIsland > 0.35

        // C² smooth-minimum radius `k`:
        // - Constant (~18pt collapsed, ~20pt expanding) while merging/necking -> exact saddle split at gap ≈ 6.0pt
        // - Relaxes smoothly to 0 across `gap = 6.1..8.2pt` so both rebounding surfaces flatten into crisp
        //   resting geometry at `8.5pt` (and the fast analytical path takes over at 0% CPU!).
        let maxK = isExpanded ? 20.0 : 17.8
        let smoothK = bubbleVisible ? maxK * (1.0 - MotionCurves.smoothstep(edge0: 6.0, edge1: 8.2, x: liveGap)) : 0.0

        var finalIslandPath = pureNotchPath
        var finalDetachedPath: CGPath?
        var isLiquidConnected = false

        if bubbleVisible {
            if smoothK > 0.06 {
                let hwN = max(Double(botR + 2), Double(bodyW * 0.5 - topR))
                let rB = Double(bH * 0.5)
                let field = LiquidFieldParams(
                    notchHalfWidth: hwN,
                    notchHeight: Double(bodyH),
                    notchTopRadius: Double(topR),
                    notchBottomRadius: Double(botR),
                    bubbleFlatHalf: max(0.0, Double(bW * 0.5) - rB),
                    bubbleCenterY: Double(bubbleRect.midY),
                    bubbleRadius: rB,
                    hasBubble: true,
                    smoothRadius: smoothK,
                    neckFocus: max(14.0, Double(bW) * 0.34)
                )
                let solution = liquidSolver.solve(field, cellSize: 1.9)
                if solution.notchChain.count >= 2 {
                    finalIslandPath = Self.makeUnifiedNotchPath(
                        centerX: centerX,
                        notchHalfWidth: CGFloat(hwN),
                        topRadius: topR,
                        chain: solution.notchChain
                    )
                }
                if let detachedLoop = solution.detachedLoop, detachedLoop.count >= 4 {
                    finalDetachedPath = Self.makeClosedContourPath(centerX: centerX, loop: detachedLoop)
                }
                isLiquidConnected = solution.isConnected
            } else {
                // Fully detached & calm: skip SDF grid completely (0.00ms) and render exact crisp capsule.
                finalDetachedPath = CGPath(
                    roundedRect: bubbleRect,
                    cornerWidth: bH * 0.5,
                    cornerHeight: bH * 0.5,
                    transform: nil
                )
                isLiquidConnected = false
            }

            // Inject a gentle oblate liquid recoil the exact frame the SDF saddle splits on spit-out.
            if wasLiquidConnected && !isLiquidConnected && bubbleAppearSpring.velocity > 0.05 {
                dropletSquashSpring.velocity -= 0.95
            }
            wasLiquidConnected = isLiquidConnected

            if let detachedPath = finalDetachedPath {
                applyBubbleOpticalStyleIfNeeded(activeBubbleOpticalStyle)

                detachedBubbleLayer.path = detachedPath
                detachedBubbleLayer.opacity = 1
                // Fade drop shadow, semantic ambient glow, and directional glass rim in smoothly
                // ONLY AFTER saddle detachment so the pure black liquid neck stays spotless.
                let detachReveal = MotionCurves.smoothstep(edge0: 5.9, edge1: 8.3, x: liveGap) * exposedFactor
                let rimReveal = MotionCurves.smoothstep(edge0: 6.2, edge1: 8.4, x: liveGap) * exposedFactor

                detachedBubbleLayer.shadowOpacity = Float(0.28 * detachReveal)
                detachedBubbleLayer.shadowPath = detachReveal > 0.005 ? detachedPath : nil

                if detachReveal > 0.005 {
                    detachedBubbleGlowLayer.path = detachedPath
                    detachedBubbleGlowLayer.opacity = 1
                    detachedBubbleGlowLayer.shadowOpacity = Float(bubbleGlowPeakOpacity(for: activeBubbleOpticalStyle) * detachReveal)
                    detachedBubbleGlowLayer.shadowPath = detachedPath
                } else {
                    detachedBubbleGlowLayer.path = nil
                    detachedBubbleGlowLayer.opacity = 0
                    detachedBubbleGlowLayer.shadowOpacity = 0
                    detachedBubbleGlowLayer.shadowPath = nil
                }

                if rimReveal > 0.005 {
                    let gradFrame = detachedPath.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
                    var localTx = CGAffineTransform(translationX: -gradFrame.minX, y: -gradFrame.minY)
                    detachedBubbleRimGradientLayer.isHidden = false
                    detachedBubbleRimGradientLayer.frame = gradFrame
                    detachedBubbleRimMaskLayer.frame = detachedBubbleRimGradientLayer.bounds
                    detachedBubbleRimMaskLayer.path = detachedPath.copy(using: &localTx)
                    detachedBubbleRimGradientLayer.opacity = Float(rimReveal)
                } else {
                    detachedBubbleRimGradientLayer.isHidden = true
                    detachedBubbleRimGradientLayer.opacity = 0
                    detachedBubbleRimMaskLayer.path = nil
                }
            } else {
                detachedBubbleGlowLayer.path = nil
                detachedBubbleGlowLayer.opacity = 0
                detachedBubbleGlowLayer.shadowOpacity = 0
                detachedBubbleGlowLayer.shadowPath = nil
                detachedBubbleLayer.path = nil
                detachedBubbleLayer.opacity = 0
                detachedBubbleLayer.shadowOpacity = 0
                detachedBubbleLayer.shadowPath = nil
                detachedBubbleRimGradientLayer.isHidden = true
                detachedBubbleRimGradientLayer.opacity = 0
                detachedBubbleRimMaskLayer.path = nil
            }

            liveBubbleHitRect = (!isExpanded && !isLiquidConnected && liveGap > 0)
                ? bubbleRect.insetBy(dx: -4, dy: -3)
                : .zero

            // Keep bubbleHost at its stable resting width (never shrinking SwiftUI layout to 30pt and
            // truncating text!) and bloom content smoothly only once detached and near full width.
            let contentAlpha = (!isLiquidConnected)
                ? MotionCurves.smoothstep(edge0: 0.80, edge1: 0.98, x: clampedAppear) * exposedFactor
                : 0.0
            if contentAlpha > 0.01 {
                bubbleHost.isHidden = false
                let stableFrame = CGRect(
                    x: bubbleRect.midX - targetFullW * 0.5,
                    y: bubbleRect.midY - targetFullH * 0.5,
                    width: targetFullW,
                    height: targetFullH
                )
                if bubbleHost.frame != stableFrame {
                    bubbleHost.frame = stableFrame
                }
                bubbleHost.alphaValue = CGFloat(contentAlpha)
                let contentScale = CGFloat(0.86 + 0.14 * contentAlpha) * hoverScale
                if abs(contentScale - 1.0) < 0.002 {
                    bubbleHost.layer?.transform = CATransform3DIdentity
                } else {
                    var t = CATransform3DIdentity
                    t = CATransform3DTranslate(t, targetFullW * 0.5, targetFullH * 0.5, 0)
                    t = CATransform3DScale(t, contentScale, contentScale, 1)
                    t = CATransform3DTranslate(t, -targetFullW * 0.5, -targetFullH * 0.5, 0)
                    bubbleHost.layer?.transform = t
                }
            } else {
                bubbleHost.isHidden = true
            }
        } else {
            wasLiquidConnected = false
            detachedBubbleGlowLayer.path = nil
            detachedBubbleGlowLayer.opacity = 0
            detachedBubbleGlowLayer.shadowOpacity = 0
            detachedBubbleGlowLayer.shadowPath = nil
            detachedBubbleLayer.path = nil
            detachedBubbleLayer.opacity = 0
            detachedBubbleLayer.shadowOpacity = 0
            detachedBubbleLayer.shadowPath = nil
            detachedBubbleRimGradientLayer.isHidden = true
            detachedBubbleRimGradientLayer.opacity = 0
            detachedBubbleRimMaskLayer.path = nil
            liveBubbleHitRect = .zero
            bubbleHost.isHidden = true
        }

        islandLayer.path = finalIslandPath
        // Delay the large drawer drop shadow and subtle ambient lift slightly past initial merge
        // so the merging liquid neck stays spotless, and pass shadowPath directly for zero offscreen work.
        let drawerShadowFactor = MotionCurves.smoothstep(edge0: 0.08, edge1: 0.55, x: expandProgress)
        islandLayer.shadowOpacity = Float(drawerShadowFactor * 0.44)
        islandLayer.shadowPath = drawerShadowFactor > 0.005 ? finalIslandPath : nil

        if drawerShadowFactor > 0.005 {
            islandAmbientGlowLayer.path = finalIslandPath
            islandAmbientGlowLayer.opacity = 1
            islandAmbientGlowLayer.shadowOpacity = Float(drawerShadowFactor * 0.12)
            islandAmbientGlowLayer.shadowPath = finalIslandPath
        } else {
            islandAmbientGlowLayer.path = nil
            islandAmbientGlowLayer.opacity = 0
            islandAmbientGlowLayer.shadowOpacity = 0
            islandAmbientGlowLayer.shadowPath = nil
        }

        applyDrawerRimStyleIfNeeded(dragHovering: isDragHovering)
        let externalRim: Float = hasPhysicalNotch ? 0 : 0.65
        let drawerRimOpacity: Float = isDragHovering
            ? 1.0
            : max(externalRim, Float(MotionCurves.smoothstep(edge0: 0.06, edge1: 0.52, x: expandProgress)))
        if drawerRimOpacity > 0.005 {
            let rimFrame = finalIslandPath.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
            var localTx = CGAffineTransform(translationX: -rimFrame.minX, y: -rimFrame.minY)
            rimGradientLayer.isHidden = false
            rimGradientLayer.frame = rimFrame
            rimMaskLayer.frame = rimGradientLayer.bounds
            rimMaskLayer.path = finalIslandPath.copy(using: &localTx)
            rimGradientLayer.opacity = drawerRimOpacity
        } else {
            rimGradientLayer.isHidden = true
            rimGradientLayer.opacity = 0
            rimMaskLayer.path = nil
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

    /// Stitches the crisp top concave notch ears seamlessly onto the C² SDF bottom chain
    /// (which already includes the fused droplet whenever connected) as ONE unified CGPath.
    private static func makeUnifiedNotchPath(
        centerX: CGFloat,
        notchHalfWidth: CGFloat,
        topRadius: CGFloat,
        chain: [LiquidContourVertex]
    ) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: centerX - notchHalfWidth - topRadius, y: 0))
        path.addLine(to: CGPoint(x: centerX + notchHalfWidth + topRadius, y: 0))
        path.addQuadCurve(
            to: CGPoint(x: centerX + notchHalfWidth, y: topRadius),
            control: CGPoint(x: centerX + notchHalfWidth, y: 0)
        )
        path.addLine(to: CGPoint(x: centerX + CGFloat(chain[0].x), y: CGFloat(chain[0].y)))
        appendHermiteChain(chain, centerX: centerX, closed: false, to: path)
        path.addLine(to: CGPoint(x: centerX - notchHalfWidth, y: topRadius))
        path.addQuadCurve(
            to: CGPoint(x: centerX - notchHalfWidth - topRadius, y: 0),
            control: CGPoint(x: centerX - notchHalfWidth, y: 0)
        )
        path.closeSubpath()
        return path
    }

    private static func makeClosedContourPath(centerX: CGFloat, loop: [LiquidContourVertex]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: centerX + CGFloat(loop[0].x), y: CGFloat(loop[0].y)))
        appendHermiteChain(loop, centerX: centerX, closed: true, to: path)
        path.closeSubpath()
        return path
    }

    private static func appendHermiteChain(
        _ vertices: [LiquidContourVertex],
        centerX: CGFloat,
        closed: Bool,
        to path: CGMutablePath
    ) {
        let n = vertices.count
        guard n >= 2 else { return }
        let segCount = closed ? n : (n - 1)
        for i in 0..<segCount {
            let p0 = vertices[i]
            let p1 = vertices[(i + 1) % n]
            let h = hypot(p1.x - p0.x, p1.y - p0.y) * (1.0 / 3.0)
            path.addCurve(
                to: CGPoint(x: centerX + CGFloat(p1.x), y: CGFloat(p1.y)),
                control1: CGPoint(x: centerX + CGFloat(p0.x + p0.tx * h), y: CGFloat(p0.y + p0.ty * h)),
                control2: CGPoint(x: centerX + CGFloat(p1.x - p1.tx * h), y: CGFloat(p1.y - p1.ty * h))
            )
        }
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
