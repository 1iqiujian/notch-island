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
    private static let maxBubbleSlots = 5
    private static let bubbleSlotHeight: CGFloat = 26
    private static let bubbleSlotGap: CGFloat = 7
    private static let taskCloseExtraWidth: CGFloat = 20

    private weak var controller: NotchIslandController?
    private let drawerHost: NSHostingView<NotchDrawerContentView>
    private let slotViews: [BubbleSlotView]
    private let dragStripView: NotchDragStripView

    fileprivate enum BubbleOpticalStyle: Equatable {
        case neutral
        case unread
        case taskAttention
        case taskFailed
        case taskCompleted
    }

    private struct SlotDescriptor: Equatable {
        let id: String
        let kind: BubbleSlotKind
        let opticalStyle: BubbleOpticalStyle
        let baseWidth: CGFloat

        var isDismissible: Bool {
            switch kind {
            case .task, .unread: true
            case .hud, .overflow: false
            }
        }
    }

    private let islandAmbientGlowLayer = CAShapeLayer()
    private let islandLayer = CAShapeLayer()
    private let rimGradientLayer = CAGradientLayer()
    private let rimMaskLayer = CAShapeLayer()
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
    private var bubbleStackExpandSpring = Spring1D(value: 0)
    private var dropletSquashSpring = Spring1D(value: 0)
    /// Monotonic 0...1 open/close progress so height changes between tabs while already expanded
    /// never re-trigger initial-open `drawerHost.layer?.transform` or fade transitions.
    private var expandRevealProgress: Double = 0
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
    private var isBubbleStackExpanded = false
    private var activeSlots: [SlotDescriptor] = []
    private var currentNotificationSnapshot: BubbleStackSnapshot?
    private var appliedRimDragHover: Bool?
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

    var isBubbleStackExpandedVisualState: Bool {
        isBubbleStackExpanded || bubbleStackExpandSpring.value > 0.02
    }

    private var isHoveringNotch = false
    private var isPressingNotch = false
    private var hoveredSlotIndex: Int?
    private var hoveredCloseSlotIndex: Int?
    private var pressedSlotIndex: Int?
    private var pointerOffsetNormalizedX: Double = 0
    private var pointerDepthNormalizedY: Double = 0

    private var liveNotchHitRect: CGRect = .zero
    private var liveSlotHitRects: [CGRect] = []
    private var hoverTrackingArea: NSTrackingArea?
    private struct SyncState: Equatable {
        let geometry: ActiveDisplayGeometry
        let windowMinX: CGFloat
        let expanded: Bool
        let drawerWidth: CGFloat
        let drawerHeight: CGFloat
        let bubble: BuddingBubble?
        let bubbleStackExpanded: Bool
        let dragHovering: Bool
    }

    private var lastSyncState: SyncState?

    override var isFlipped: Bool { true }

    init(controller: NotchIslandController) {
        self.controller = controller
        self.drawerHost = FirstMouseHostingView(rootView: NotchDrawerContentView(controller: controller))
        self.slotViews = (0..<Self.maxBubbleSlots).map { _ in BubbleSlotView(controller: controller) }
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

        // Add pooled bubble slot views back-to-front so slot 0 (front stack card) ALWAYS renders
        // above tucked peek cards (slots 1..4) without text bleed-through.
        for slotView in slotViews.reversed() {
            slotView.isHidden = true
            addSubview(slotView)
        }

        drawerHost.sizingOptions = []
        drawerHost.wantsLayer = true
        drawerHost.layer?.backgroundColor = NSColor.clear.cgColor
        drawerHost.layer?.mask = drawerMaskLayer
        drawerHost.isHidden = true
        addSubview(drawerHost)
    }

    static func estimatedExpandedBubbleRowWidth(for bubble: BuddingBubble?) -> CGFloat {
        let slots = makeSlotDescriptors(for: bubble)
        guard !slots.isEmpty else { return 0 }
        let totalBase = slots.reduce(CGFloat(0)) { $0 + $1.baseWidth }
        let gaps = bubbleSlotGap * CGFloat(max(0, slots.count - 1))
        let hoverCloseSlack: CGFloat = slots.contains(where: \.isDismissible) ? taskCloseExtraWidth : 0
        return totalBase + gaps + hoverCloseSlack
    }

    private static func makeSlotDescriptors(for bubble: BuddingBubble?) -> [SlotDescriptor] {
        guard let bubble else { return [] }
        switch bubble {
        case .hud(let event):
            return [SlotDescriptor(
                id: "hud:\(event.kind.rawValue)",
                kind: .hud(event),
                opticalStyle: .neutral,
                baseWidth: 122
            )]
        case .notifications(let snapshot):
            var result: [SlotDescriptor] = snapshot.visibleItems.map { item in
                switch item {
                case .task(let record):
                    let style: BubbleOpticalStyle = switch record.status {
                    case .needsAttention: .taskAttention
                    case .failed: .taskFailed
                    case .completed: .taskCompleted
                    case .running: .neutral
                    }
                    return SlotDescriptor(
                        id: item.id,
                        kind: .task(record),
                        opticalStyle: style,
                        baseWidth: measuredSlotWidth(for: .task(record), stackHiddenCount: 0, showClose: false)
                    )
                case .unread(let app):
                    return SlotDescriptor(
                        id: item.id,
                        kind: .unread(app),
                        opticalStyle: .unread,
                        baseWidth: measuredSlotWidth(for: .unread(app), stackHiddenCount: 0, showClose: false)
                    )
                }
            }
            if !snapshot.overflowItems.isEmpty {
                let count = snapshot.overflowItems.count
                result.append(SlotDescriptor(
                    id: "overflow:\(count)",
                    kind: .overflow(count),
                    opticalStyle: .neutral,
                    baseWidth: measuredSlotWidth(for: .overflow(count), stackHiddenCount: 0, showClose: false)
                ))
            }
            return Array(result.prefix(maxBubbleSlots))
        }
    }

    private static func measuredTextWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return ceil(width)
    }

    private static func stackBadgeExtraWidth(for hiddenCount: Int) -> CGFloat {
        guard hiddenCount > 0 else { return 0 }
        let textW = measuredTextWidth("+\(hiddenCount)", size: 9.5, weight: .bold)
        return textW + 15.5
    }

    private static func measuredSlotWidth(
        for kind: BubbleSlotKind,
        stackHiddenCount: Int,
        showClose: Bool
    ) -> CGFloat {
        switch kind {
        case .hud:
            return 122
        case .task(let record):
            let textW = measuredTextWidth(record.compactBubbleText, size: 10.5, weight: .semibold)
            let base = min(154, max(78, 9 + 12 + 5.5 + textW + 9))
            let stackExtra = stackBadgeExtraWidth(for: stackHiddenCount)
            let closeExtra: CGFloat = showClose ? taskCloseExtraWidth : 0
            return min(204, base + stackExtra + closeExtra)
        case .unread(let app):
            let badgeW: CGFloat
            if let text = app.badge.displayText, !text.isEmpty {
                badgeW = max(18, measuredTextWidth(text, size: 10.5, weight: .bold) + 11)
            } else {
                badgeW = 7
            }
            let base = max(48, 8 + 16 + 5 + badgeW + 8)
            let stackExtra = stackBadgeExtraWidth(for: stackHiddenCount)
            let closeExtra: CGFloat = showClose ? taskCloseExtraWidth : 0
            return base + stackExtra + closeExtra
        case .overflow(let count):
            let textW = measuredTextWidth("+\(count)", size: 10.5, weight: .bold)
            return max(34, textW + 16)
        }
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
        bubbleStackExpanded: Bool,
        dragHovering: Bool
    ) {
        let next = SyncState(
            geometry: geometry,
            windowMinX: windowMinX,
            expanded: expanded,
            drawerWidth: drawerWidth,
            drawerHeight: drawerHeight,
            bubble: bubble,
            bubbleStackExpanded: bubbleStackExpanded,
            dragHovering: dragHovering
        )
        guard lastSyncState != next || isAnimating else { return }
        let isFirstSync = lastSyncState == nil
        let previousLeadID = activeSlots.first?.id
        let previousNotificationCount = currentNotificationSnapshot?.items.count ?? 0
        let hadActiveBubble = hasActiveBubble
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
            hoveredSlotIndex = nil
            hoveredCloseSlotIndex = nil
            pressedSlotIndex = nil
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
            let nextSlots = Self.makeSlotDescriptors(for: bubble)
            hasActiveBubble = !nextSlots.isEmpty
            let nextSnapshot: BubbleStackSnapshot? = if case .notifications(let snap) = bubble { snap } else { nil }
            currentNotificationSnapshot = nextSnapshot
            isBubbleStackExpanded = bubbleStackExpanded && (nextSnapshot?.isStackable ?? false)

            let oldSlotCount = activeSlots.count
            activeSlots = nextSlots
            if oldSlotCount != nextSlots.count {
                hoveredSlotIndex = nil
                hoveredCloseSlotIndex = nil
                pressedSlotIndex = nil
            }

            // Snap newly appearing slot widths so freshly emerging droplets or newly added stack cards
            // start at their exact natural width without stretching from a stale slot width.
            for idx in 0..<nextSlots.count {
                let targetW = targetSlotWidth(at: idx)
                if !hadActiveBubble || idx >= oldSlotCount {
                    slotViews[idx].widthSpring.snap(to: Double(targetW))
                    slotViews[idx].hoverSpring.snap(to: 1.0)
                }
            }

            // Give a subtle liquid arrival pulse when a new notification rises to the front of an already-visible bubble.
            let nextLeadID = nextSlots.first?.id
            let nextCount = nextSnapshot?.items.count ?? 0
            if hadActiveBubble && bubbleAppearSpring.value > 0.85 && !isBubbleStackExpanded,
               (nextLeadID != previousLeadID || nextCount > previousNotificationCount)
            {
                dropletSquashSpring.velocity -= 0.55
            }
        } else {
            hasActiveBubble = false
            isBubbleStackExpanded = false
            hoveredSlotIndex = nil
            hoveredCloseSlotIndex = nil
            pressedSlotIndex = nil
        }

        if isFirstSync || geometryChanged {
            if !isExpanded {
                widthSpring.snap(to: Double(collapsedBaseWidth))
                heightSpring.snap(to: Double(baseBarHeight))
                topRadiusSpring.snap(to: 8)
                bottomRadiusSpring.snap(to: 11)
                expandRevealProgress = 0
            } else if isFirstSync {
                expandRevealProgress = 1
            }
            if !hasActiveBubble {
                bubbleAppearSpring.snap(to: 0)
                bubbleStackExpandSpring.snap(to: 0)
            }
        }

        updateSpringTargets()
        renderFrame()
        wakeAnimation()
    }

    private func slotShowsCloseButton(at index: Int) -> Bool {
        guard index >= 0 && index < activeSlots.count else { return false }
        guard activeSlots[index].isDismissible else { return false }
        if !isBubbleStackExpanded && activeSlots.count > 1 {
            return index == 0 && hoveredSlotIndex == 0
        }
        return hoveredSlotIndex == index
    }

    private func collapsedStackHiddenCountForFront() -> Int {
        guard let snap = currentNotificationSnapshot, snap.isStackable else { return 0 }
        guard !isBubbleStackExpanded else { return 0 }
        return snap.hiddenStackCount
    }

    private func targetSlotWidth(at index: Int) -> CGFloat {
        guard index >= 0 && index < activeSlots.count else { return 58 }
        let slot = activeSlots[index]
        let hiddenCount = (index == 0 && !isBubbleStackExpanded && (currentNotificationSnapshot?.isStackable ?? false))
            ? (currentNotificationSnapshot?.hiddenStackCount ?? 0)
            : 0
        let showClose = slotShowsCloseButton(at: index)
        return Self.measuredSlotWidth(for: slot.kind, stackHiddenCount: hiddenCount, showClose: showClose)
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
            bubbleStackExpandSpring.target = 0
            dropletSquashSpring.target = 0
            for slotView in slotViews {
                slotView.hoverSpring.target = 1.0
            }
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
            let canFanOut = shouldShowBubbleNow && isBubbleStackExpanded && activeSlots.count > 1
            bubbleStackExpandSpring.target = canFanOut ? 1.0 : 0.0
            dropletSquashSpring.target = 0

            for idx in 0..<Self.maxBubbleSlots {
                if idx < activeSlots.count {
                    slotViews[idx].widthSpring.target = Double(targetSlotWidth(at: idx))
                    let isPressed = pressedSlotIndex == idx
                    let isHovered = hoveredSlotIndex == idx
                    let scale: Double = isPressed ? 0.94 : (isHovered ? 1.04 : 1.0)
                    slotViews[idx].hoverSpring.target = shouldShowBubbleNow ? scale : 1.0
                } else {
                    slotViews[idx].hoverSpring.target = 1.0
                }
            }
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
        bubbleStackExpandSpring.snap(to: bubbleStackExpandSpring.target)
        for slotView in slotViews {
            slotView.widthSpring.snap(to: slotView.widthSpring.target)
            slotView.hoverSpring.snap(to: slotView.hoverSpring.target)
        }
        dropletSquashSpring.snap(to: 0)
        expandRevealProgress = isExpanded ? 1.0 : 0.0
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
        // Collapsed dismiss (0.32 / 0.90): crisp, swift liquid merge back into the flat notch.
        let bubbleResponse = isBubblingOut ? 0.48 : (isExpanded ? 0.30 : 0.32)
        let bubbleDamping = isBubblingOut ? 0.68 : 0.90
        active = bubbleAppearSpring.step(
            dt: dt, response: bubbleResponse, dampingRatio: bubbleDamping,
            positionEpsilon: 0.002, velocityEpsilon: 0.01
        ) || active
        let isFanningOut = bubbleStackExpandSpring.target > 0.5
        active = bubbleStackExpandSpring.step(
            dt: dt,
            response: isFanningOut ? 0.34 : 0.28,
            dampingRatio: isFanningOut ? 0.74 : 0.84,
            positionEpsilon: 0.002,
            velocityEpsilon: 0.01
        ) || active
        for idx in 0..<activeSlots.count {
            active = slotViews[idx].widthSpring.step(dt: dt, response: 0.28, dampingRatio: 0.78) || active
            active = slotViews[idx].hoverSpring.step(
                dt: dt, response: 0.22, dampingRatio: 0.60,
                positionEpsilon: 0.002, velocityEpsilon: 0.01
            ) || active
        }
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
        // Kept monotonic per open/close transition so already-expanded tab-height resizes never
        // re-apply the initial-open scale/slide transform or desync visual content from AppKit hitTest.
        let maxDeltaH = max(1, expandedHeight - baseBarHeight)
        let heightRatio = min(max(Double(bodyH - baseBarHeight) / Double(maxDeltaH), 0), 1)
        if isExpanded {
            expandRevealProgress = max(expandRevealProgress, heightRatio)
        } else {
            expandRevealProgress = min(expandRevealProgress, heightRatio)
        }
        let expandProgress = expandRevealProgress

        // Bottom-centered C² liquid droplet + stackable multi-bubble horizontal fan:
        // - Slot 0 emerges as a genuine rounded black liquid bead through the C² capillary neck and blooms
        //   into the front pill; stacked notifications peek beneath it as layered obsidian cards.
        // - Clicking the stack smoothly springs all slots outward horizontally into independent pills.
        let bubbleAppear = CGFloat(max(0, bubbleAppearSpring.value))
        let clampedAppear = Double(min(max(bubbleAppear, 0), 1))
        let stackExpand = CGFloat(min(max(bubbleStackExpandSpring.value, 0), 1))
        let slotCount = activeSlots.count
        let targetFullH = Self.bubbleSlotHeight
        let frontTargetW = slotCount > 0 ? CGFloat(max(Double(targetFullH), slotViews[0].widthSpring.value)) : 58
        let frontHoverScale = slotCount > 0 ? CGFloat(slotViews[0].hoverSpring.value) : 1.0

        let baseH = CGFloat(22.0 + 4.0 * MotionCurves.smoothstep(edge0: 0.10, edge1: 0.82, x: clampedAppear))
        let widthBloom = MotionCurves.smoothstep(edge0: 0.58, edge1: 0.98, x: clampedAppear)
        let baseW0 = baseH + (frontTargetW - baseH) * CGFloat(widthBloom)

        // Subtle volume-conserving liquid recoil wobble immediately after capillary pinch-off or arrival.
        let squash = max(-0.08, min(0.08, dropletSquashSpring.value))
        let bH0 = baseH * CGFloat(1.0 + squash) * (stackExpand < 0.05 ? frontHoverScale : 1.0)
        let bW0 = max(bH0, baseW0 * CGFloat(1.0 / sqrt(max(0.85, 1.0 + squash))) * (stackExpand < 0.05 ? frontHoverScale : 1.0))

        let anchorNotchBottomY: CGFloat = isExpanded
            ? coalesceAnchorY
            : min(bodyRect.maxY, baseBarHeight + 10.0)
        let startTopY = anchorNotchBottomY - bH0 * 0.92
        let endTopY = anchorNotchBottomY + 8.5
        let bTopY = startTopY + (endTopY - startTopY) * bubbleAppear
        let frontStackHidden = collapsedStackHiddenCountForFront()
        let leadStackedMinX: CGFloat
        if slotCount > 0 && frontStackHidden > 0 && stackExpand < 0.05 {
            // While collapsed-stack hover protrudes the clear-all × on the right, keep the left edge
            // anchored to the unhovered centered pill so icon/title/+N stay 100% stationary under the cursor,
            // while still centering cleanly during initial bead emergence (`bW0 < scaledRestW0`).
            let restW0 = Self.measuredSlotWidth(
                for: activeSlots[0].kind,
                stackHiddenCount: frontStackHidden,
                showClose: false
            )
            let scaledRestW0 = restW0 * frontHoverScale
            let extraRight = max(0, bW0 - scaledRestW0)
            leadStackedMinX = centerX - (bW0 - extraRight) * 0.5
        } else {
            leadStackedMinX = centerX - bW0 * 0.5
        }
        let leadStackedRect = CGRect(x: leadStackedMinX, y: bTopY, width: bW0, height: bH0)

        let protrudingBelowIsland = Double(leadStackedRect.maxY - bodyRect.maxY)
        let exposedFactor = MotionCurves.smoothstep(edge0: 0.0, edge1: 5.0, x: protrudingBelowIsland)
        let liveGap = Double(leadStackedRect.minY - bodyRect.maxY)
        let bubbleVisible = slotCount > 0 && bubbleAppear > 0.015 && protrudingBelowIsland > 0.35

        // C² smooth-minimum radius `k` runs during liquid emergence/merge when stacked (`stackExpand < 0.02`).
        let maxK = isExpanded ? 20.0 : 17.8
        let smoothK = (bubbleVisible && stackExpand < 0.02)
            ? maxK * (1.0 - MotionCurves.smoothstep(edge0: 6.0, edge1: 8.2, x: liveGap))
            : 0.0

        var finalIslandPath = pureNotchPath
        var leadSDFDetachedPath: CGPath?
        var isLiquidConnected = false

        if bubbleVisible {
            if smoothK > 0.06 {
                let hwN = max(Double(botR + 2), Double(bodyW * 0.5 - topR))
                let rB = Double(bH0 * 0.5)
                let field = LiquidFieldParams(
                    notchHalfWidth: hwN,
                    notchHeight: Double(bodyH),
                    notchTopRadius: Double(topR),
                    notchBottomRadius: Double(botR),
                    bubbleFlatHalf: max(0.0, Double(bW0 * 0.5) - rB),
                    bubbleCenterY: Double(leadStackedRect.midY),
                    bubbleRadius: rB,
                    hasBubble: true,
                    smoothRadius: smoothK,
                    neckFocus: max(14.0, Double(bW0) * 0.34)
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
                    leadSDFDetachedPath = Self.makeClosedContourPath(centerX: centerX, loop: detachedLoop)
                }
                isLiquidConnected = solution.isConnected
            } else {
                isLiquidConnected = false
            }

            // Inject a gentle oblate liquid recoil the exact frame the SDF saddle splits on spit-out.
            if wasLiquidConnected && !isLiquidConnected && bubbleAppearSpring.velocity > 0.05 {
                dropletSquashSpring.velocity -= 0.95
            }
            wasLiquidConnected = isLiquidConnected

            if isLiquidConnected {
                for slotView in slotViews {
                    slotView.hideCleanly()
                }
                liveSlotHitRects = []
            } else if let controller {
                let detachReveal = MotionCurves.smoothstep(edge0: 5.9, edge1: 8.3, x: liveGap) * exposedFactor
                let rimReveal = MotionCurves.smoothstep(edge0: 6.2, edge1: 8.4, x: liveGap) * exposedFactor
                let frontContentAlpha = CGFloat(MotionCurves.smoothstep(edge0: 0.80, edge1: 0.98, x: clampedAppear) * exposedFactor)
                let siblingContentAlpha = CGFloat(MotionCurves.smoothstep(edge0: 0.28, edge1: 0.78, x: Double(stackExpand)) * detachReveal)

                // Precompute horizontally fanned-out rects (single centered row at `bTopY`).
                let expandedWidths: [CGFloat] = (0..<slotCount).map {
                    CGFloat(max(Double(targetFullH), slotViews[$0].widthSpring.value))
                }
                let totalExpandedW = expandedWidths.reduce(0, +) + Self.bubbleSlotGap * CGFloat(max(0, slotCount - 1))
                let rawStartX = centerX - totalExpandedW * 0.5
                let clampedStartX = min(max(10, rawStartX), max(10, bounds.width - totalExpandedW - 10))
                var expandedRects: [CGRect] = []
                expandedRects.reserveCapacity(slotCount)
                var cursorX = clampedStartX
                for i in 0..<slotCount {
                    expandedRects.append(CGRect(x: cursorX, y: bTopY, width: expandedWidths[i], height: targetFullH))
                    cursorX += expandedWidths[i] + Self.bubbleSlotGap
                }

                // Compute stacked rects (slot 0 front; slots 1 & 2 peek cleanly beneath like obsidian cards).
                let peekAnchorW: CGFloat = if slotCount > 0 && frontStackHidden > 0 {
                    min(bW0, Self.measuredSlotWidth(for: activeSlots[0].kind, stackHiddenCount: frontStackHidden, showClose: false))
                } else {
                    bW0
                }
                let peek1W = max(36, peekAnchorW - 14)
                let peek1Rect = CGRect(x: centerX - peek1W * 0.5, y: bTopY + 4.5, width: peek1W, height: max(20, bH0 - 2))
                let peek2W = max(30, peekAnchorW - 28)
                let peek2Rect = CGRect(x: centerX - peek2W * 0.5, y: bTopY + 8.0, width: peek2W, height: max(18, bH0 - 4))

                var nextHitRects: [CGRect] = []
                nextHitRects.reserveCapacity(slotCount)

                for i in 0..<Self.maxBubbleSlots {
                    guard i < slotCount else {
                        slotViews[i].hideCleanly()
                        continue
                    }

                    let slot = activeSlots[i]
                    let stackedRect: CGRect = switch i {
                    case 0: leadStackedRect
                    case 1: peek1Rect
                    default: peek2Rect
                    }

                    var liveRect = Self.lerpRect(stackedRect, expandedRects[i], t: stackExpand)
                    let slotHoverScale = CGFloat(slotViews[i].hoverSpring.value)
                    if i > 0 || stackExpand >= 0.05 {
                        let scaledW = liveRect.width * slotHoverScale
                        let scaledH = liveRect.height * slotHoverScale
                        liveRect = CGRect(
                            x: liveRect.midX - scaledW * 0.5,
                            y: liveRect.midY - scaledH * 0.5,
                            width: scaledW,
                            height: scaledH
                        )
                    }

                    let layerOpacity: Float
                    if i == 0 {
                        layerOpacity = 1.0
                    } else if i == 1 {
                        layerOpacity = Float(detachReveal * (0.94 + 0.06 * Double(stackExpand)))
                    } else if i == 2 {
                        layerOpacity = Float(detachReveal * (0.86 + 0.14 * Double(stackExpand)))
                    } else {
                        let emerge = MotionCurves.smoothstep(edge0: 0.12, edge1: 0.55, x: Double(stackExpand))
                        layerOpacity = Float(detachReveal * emerge)
                    }

                    if layerOpacity <= 0.01 {
                        slotViews[i].hideCleanly()
                        if isBubbleStackExpanded || stackExpand >= 0.25 {
                            nextHitRects.append(.zero)
                        }
                        continue
                    }

                    let localPath: CGPath
                    if i == 0, let sdfPath = leadSDFDetachedPath {
                        var localTx = CGAffineTransform(translationX: -liveRect.minX, y: -liveRect.minY)
                        localPath = sdfPath.copy(using: &localTx) ?? CGPath(
                            roundedRect: CGRect(origin: .zero, size: liveRect.size),
                            cornerWidth: liveRect.height * 0.5,
                            cornerHeight: liveRect.height * 0.5,
                            transform: nil
                        )
                    } else {
                        localPath = CGPath(
                            roundedRect: CGRect(origin: .zero, size: liveRect.size),
                            cornerWidth: liveRect.height * 0.5,
                            cornerHeight: liveRect.height * 0.5,
                            transform: nil
                        )
                    }

                    let showClose = slotShowsCloseButton(at: i)
                    let model = BubbleSlotRenderModel(
                        kind: slot.kind,
                        stackHiddenCount: i == 0 ? frontStackHidden : 0,
                        showCloseButton: showClose,
                        isCloseHovered: showClose && hoveredCloseSlotIndex == i
                    )
                    let contentAlpha = i == 0 ? frontContentAlpha : siblingContentAlpha
                    let stableContentW = expandedWidths[i]
                    let contentScale = i == 0
                        ? CGFloat(0.86 + 0.14 * Double(frontContentAlpha)) * slotHoverScale
                        : CGFloat(0.88 + 0.12 * Double(stackExpand)) * slotHoverScale

                    let slotDetachReveal = i == 0 ? detachReveal : detachReveal * (0.65 + 0.35 * Double(stackExpand))
                    let slotRimReveal = i == 0 ? rimReveal : rimReveal * (0.72 + 0.28 * Double(stackExpand))

                    slotViews[i].render(
                        frame: liveRect,
                        localPath: localPath,
                        opticalStyle: slot.opticalStyle,
                        detachReveal: slotDetachReveal,
                        rimReveal: slotRimReveal,
                        layerOpacity: layerOpacity,
                        contentAlpha: contentAlpha,
                        contentScale: contentScale,
                        contentSize: CGSize(width: stableContentW, height: targetFullH),
                        model: model,
                        controller: controller
                    )

                    if !isExpanded && liveGap > 0 {
                        if isBubbleStackExpanded || stackExpand >= 0.25 {
                            nextHitRects.append(liveRect.insetBy(dx: -3, dy: -3))
                        } else if i == 0 {
                            let stackUnion = slotCount > 1
                                ? liveRect.union(slotCount > 2 ? peek2Rect : peek1Rect)
                                : liveRect
                            nextHitRects.append(stackUnion.insetBy(dx: -4, dy: -3))
                        }
                    }
                }
                liveSlotHitRects = nextHitRects
            }
        } else {
            wasLiquidConnected = false
            for slotView in slotViews {
                slotView.hideCleanly()
            }
            liveSlotHitRects = []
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

    private static func lerpRect(_ a: CGRect, _ b: CGRect, t: CGFloat) -> CGRect {
        CGRect(
            x: a.minX + (b.minX - a.minX) * t,
            y: a.minY + (b.minY - a.minY) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t
        )
    }

    private func bubbleSlotIndex(at local: CGPoint) -> Int? {
        for (idx, rect) in liveSlotHitRects.enumerated() where !rect.isEmpty && rect.contains(local) {
            return idx
        }
        return nil
    }

    func containsInteractivePoint(atScreenPoint appKitPoint: NSPoint) -> Bool {
        guard let window else { return false }
        let windowPoint = window.convertPoint(fromScreen: appKitPoint)
        let local = convert(windowPoint, from: nil)
        return liveNotchHitRect.contains(local) || bubbleSlotIndex(at: local) != nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if bubbleSlotIndex(at: local) != nil {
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
        for (idx, rect) in liveSlotHitRects.enumerated() where !rect.isEmpty {
            var padded = rect
            if idx < activeSlots.count && activeSlots[idx].isDismissible {
                // Cushion horizontally (especially rightward for collapsed-stack clear-all protrusion)
                // so widening to reveal the hover × never fires a premature mouseExited.
                let rightExtra: CGFloat = (!isBubbleStackExpanded && activeSlots.count > 1 && idx == 0) ? 28 : 14
                padded = CGRect(
                    x: padded.minX - 14,
                    y: padded.minY - 2,
                    width: padded.width + 14 + rightExtra,
                    height: padded.height + 4
                )
            }
            trackRect = trackRect.union(padded)
        }
        if !isExpanded && isBubbleStackExpandedVisualState {
            trackRect = trackRect.union(CGRect(x: 0, y: baseBarHeight, width: bounds.width, height: max(0, bounds.height - baseBarHeight)))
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
        let changed = isHoveringNotch
            || hoveredSlotIndex != nil
            || hoveredCloseSlotIndex != nil
            || isPressingNotch
            || pressedSlotIndex != nil
        isHoveringNotch = false
        hoveredSlotIndex = nil
        hoveredCloseSlotIndex = nil
        isPressingNotch = false
        pressedSlotIndex = nil
        pointerOffsetNormalizedX = 0
        pointerDepthNormalizedY = 0
        if changed {
            updateSpringTargets()
            renderFrame()
            wakeAnimation()
        }
    }

    private func isPointInCloseZone(_ local: CGPoint, slotIndex: Int) -> Bool {
        guard slotIndex >= 0 && slotIndex < liveSlotHitRects.count && slotIndex < activeSlots.count else { return false }
        guard activeSlots[slotIndex].isDismissible else { return false }
        if !isBubbleStackExpanded && activeSlots.count > 1 {
            guard slotIndex == 0 else { return false }
            // Only activate the protruded clear-all × once the pill has actually widened rightward,
            // preventing an accidental clear-all if the user clicks immediately on +N before × emerges.
            let restW = Self.measuredSlotWidth(
                for: activeSlots[0].kind,
                stackHiddenCount: collapsedStackHiddenCountForFront(),
                showClose: false
            )
            guard slotViews[0].widthSpring.value >= Double(restW) + 10.0 else { return false }
        }
        let rect = liveSlotHitRects[slotIndex]
        guard !rect.isEmpty else { return false }
        let closeRect = CGRect(
            x: rect.maxX - 24,
            y: rect.minY,
            width: 26,
            height: rect.height
        )
        return closeRect.contains(local)
    }

    private func updateHoverPointer(_ event: NSEvent) {
        guard !isExpanded else { return }
        let local = convert(event.locationInWindow, from: nil)
        let nextHoveredSlot = bubbleSlotIndex(at: local)
        let nextHoveredClose: Int? = nextHoveredSlot.flatMap { idx in
            isPointInCloseZone(local, slotIndex: idx) ? idx : nil
        }
        let inNotch = liveNotchHitRect.contains(local)

        let slotHoverChanged = (nextHoveredSlot != hoveredSlotIndex) || (nextHoveredClose != hoveredCloseSlotIndex)
        let notchHoverChanged = inNotch != isHoveringNotch
        hoveredSlotIndex = nextHoveredSlot
        hoveredCloseSlotIndex = nextHoveredClose
        isHoveringNotch = inNotch

        if inNotch {
            let anchorCenterX = notchCenterInCanvasX > 0 ? notchCenterInCanvasX : bounds.midX
            let halfW = max(1, baseNotchWidth * 0.5)
            pointerOffsetNormalizedX = min(max(Double((local.x - anchorCenterX) / halfW), -1.2), 1.2)
            pointerDepthNormalizedY = min(max(Double(local.y / (baseBarHeight + 10)), 0), 1)
        } else {
            pointerOffsetNormalizedX = 0
            pointerDepthNormalizedY = 0
        }

        if slotHoverChanged || notchHoverChanged || inNotch {
            updateSpringTargets()
            if slotHoverChanged {
                renderFrame()
            }
            wakeAnimation()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4E49 {
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        if let idx = bubbleSlotIndex(at: local) {
            pressedSlotIndex = idx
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
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4E49 {
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        if let idx = bubbleSlotIndex(at: local), idx < activeSlots.count {
            let anchor = slotViews[idx]
            if !isBubbleStackExpanded, let snapshot = currentNotificationSnapshot, snapshot.isStackable {
                controller?.handleCollapsedStackClicked(anchorView: anchor, rightClick: true)
                return
            }
            switch activeSlots[idx].kind {
            case .hud:
                controller?.handleHUDBubbleClicked()
            case .task(let record):
                controller?.handleNotificationItemClicked(.task(record), anchorView: anchor, rightClick: true)
            case .unread(let app):
                controller?.handleNotificationItemClicked(.unread(app), anchorView: anchor, rightClick: true)
            case .overflow:
                if let overflow = currentNotificationSnapshot?.overflowItems {
                    controller?.handleOverflowBubbleClicked(overflow, anchorView: anchor)
                }
            }
            return
        }
        super.rightMouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if let pressedIdx = pressedSlotIndex {
            pressedSlotIndex = nil
            updateSpringTargets()
            wakeAnimation()

            guard let releaseIdx = bubbleSlotIndex(at: local),
                  releaseIdx == pressedIdx,
                  releaseIdx < activeSlots.count
            else { return }

            let anchor = slotViews[releaseIdx]
            if case .hud = activeSlots[releaseIdx].kind {
                controller?.handleHUDBubbleClicked()
                return
            }
            if !isBubbleStackExpanded, let snapshot = currentNotificationSnapshot, snapshot.isStackable {
                if hoveredSlotIndex == 0 && isPointInCloseZone(local, slotIndex: 0) {
                    controller?.dismissAllNotificationBubbles()
                } else {
                    controller?.handleCollapsedStackClicked(anchorView: anchor, rightClick: false)
                }
                return
            }
            switch activeSlots[releaseIdx].kind {
            case .hud:
                controller?.handleHUDBubbleClicked()
            case .task(let record):
                if hoveredSlotIndex == releaseIdx && isPointInCloseZone(local, slotIndex: releaseIdx) {
                    controller?.dismissTaskBubble(id: record.id)
                } else {
                    controller?.handleNotificationItemClicked(.task(record), anchorView: anchor, rightClick: false)
                }
            case .unread(let app):
                if hoveredSlotIndex == releaseIdx && isPointInCloseZone(local, slotIndex: releaseIdx) {
                    controller?.dismissUnreadBubble(dedupKey: app.dedupKey, badge: app.badge)
                } else {
                    controller?.handleNotificationItemClicked(.unread(app), anchorView: anchor, rightClick: false)
                }
            case .overflow:
                if let overflow = currentNotificationSnapshot?.overflowItems {
                    controller?.handleOverflowBubbleClicked(overflow, anchorView: anchor)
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

/// Self-contained pooled obsidian pill view carrying its own semantic halo, directional specular rim,
/// and SwiftUI interior so stacked cards naturally occlude deeper cards in strict back-to-front Z order.
private final class BubbleSlotView: NSView {
    private let glowLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()
    private let rimGradientLayer = CAGradientLayer()
    private let rimMaskLayer = CAShapeLayer()
    private let contentHost: FirstMouseHostingView<BubbleSlotContentView>

    private var appliedOpticalStyle: LiquidNotchCanvasView.BubbleOpticalStyle?
    private var appliedModel: BubbleSlotRenderModel?

    var widthSpring = Spring1D(value: 58)
    var hoverSpring = Spring1D(value: 1)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(controller: NotchIslandController) {
        self.contentHost = FirstMouseHostingView(
            rootView: BubbleSlotContentView(controller: controller, model: .placeholder)
        )
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        glowLayer.fillColor = NSColor.black.cgColor
        glowLayer.shadowColor = NSColor.white.cgColor
        glowLayer.shadowOpacity = 0
        glowLayer.shadowRadius = 8
        glowLayer.shadowOffset = .zero
        layer?.addSublayer(glowLayer)

        fillLayer.fillColor = NSColor.black.cgColor
        fillLayer.shadowColor = NSColor.black.cgColor
        fillLayer.shadowOpacity = 0
        fillLayer.shadowRadius = 7
        fillLayer.shadowOffset = CGSize(width: 0, height: -3)
        layer?.addSublayer(fillLayer)

        rimMaskLayer.fillColor = nil
        rimMaskLayer.strokeColor = NSColor.white.cgColor
        rimMaskLayer.lineWidth = 1.15

        rimGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        rimGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        rimGradientLayer.locations = [0.0, 0.45, 1.0]
        rimGradientLayer.mask = rimMaskLayer
        rimGradientLayer.opacity = 0
        rimGradientLayer.isHidden = true
        layer?.addSublayer(rimGradientLayer)

        contentHost.sizingOptions = []
        contentHost.wantsLayer = true
        contentHost.layer?.backgroundColor = NSColor.clear.cgColor
        contentHost.isHidden = true
        addSubview(contentHost)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("BubbleSlotView is created in code")
    }

    func hideCleanly() {
        if !isHidden {
            isHidden = true
        }
        glowLayer.path = nil
        glowLayer.shadowPath = nil
        glowLayer.shadowOpacity = 0
        fillLayer.path = nil
        fillLayer.shadowPath = nil
        fillLayer.shadowOpacity = 0
        rimGradientLayer.isHidden = true
        rimGradientLayer.opacity = 0
        rimMaskLayer.path = nil
        contentHost.isHidden = true
    }

    func render(
        frame nextFrame: CGRect,
        localPath: CGPath,
        opticalStyle: LiquidNotchCanvasView.BubbleOpticalStyle,
        detachReveal: Double,
        rimReveal: Double,
        layerOpacity: Float,
        contentAlpha: CGFloat,
        contentScale: CGFloat,
        contentSize: CGSize,
        model: BubbleSlotRenderModel,
        controller: NotchIslandController
    ) {
        if isHidden { isHidden = false }
        if frame != nextFrame { frame = nextFrame }
        layer?.opacity = layerOpacity

        applyOpticalStyleIfNeeded(opticalStyle)

        fillLayer.path = localPath
        fillLayer.opacity = 1
        fillLayer.shadowOpacity = Float(0.28 * detachReveal)
        fillLayer.shadowPath = detachReveal > 0.005 ? localPath : nil

        if detachReveal > 0.005 {
            glowLayer.path = localPath
            glowLayer.opacity = 1
            glowLayer.shadowOpacity = Float(Self.glowPeakOpacity(for: opticalStyle) * detachReveal)
            glowLayer.shadowPath = localPath
        } else {
            glowLayer.path = nil
            glowLayer.opacity = 0
            glowLayer.shadowOpacity = 0
            glowLayer.shadowPath = nil
        }

        if rimReveal > 0.005 {
            let gradFrame = localPath.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
            var localTx = CGAffineTransform(translationX: -gradFrame.minX, y: -gradFrame.minY)
            rimGradientLayer.isHidden = false
            rimGradientLayer.frame = gradFrame
            rimMaskLayer.frame = rimGradientLayer.bounds
            rimMaskLayer.path = localPath.copy(using: &localTx)
            rimGradientLayer.opacity = Float(rimReveal)
        } else {
            rimGradientLayer.isHidden = true
            rimGradientLayer.opacity = 0
            rimMaskLayer.path = nil
        }

        if contentAlpha > 0.01 {
            if appliedModel != model {
                appliedModel = model
                contentHost.rootView = BubbleSlotContentView(controller: controller, model: model)
            }
            contentHost.isHidden = false
            let hostFrame = CGRect(
                x: (nextFrame.width - contentSize.width) * 0.5,
                y: (nextFrame.height - contentSize.height) * 0.5,
                width: contentSize.width,
                height: contentSize.height
            )
            if contentHost.frame != hostFrame {
                contentHost.frame = hostFrame
            }
            contentHost.alphaValue = contentAlpha
            if abs(contentScale - 1.0) < 0.002 {
                contentHost.layer?.transform = CATransform3DIdentity
            } else {
                var t = CATransform3DIdentity
                t = CATransform3DTranslate(t, contentSize.width * 0.5, contentSize.height * 0.5, 0)
                t = CATransform3DScale(t, contentScale, contentScale, 1)
                t = CATransform3DTranslate(t, -contentSize.width * 0.5, -contentSize.height * 0.5, 0)
                contentHost.layer?.transform = t
            }
        } else {
            contentHost.isHidden = true
        }
    }

    private func applyOpticalStyleIfNeeded(_ style: LiquidNotchCanvasView.BubbleOpticalStyle) {
        guard appliedOpticalStyle != style else { return }
        appliedOpticalStyle = style

        switch style {
        case .taskCompleted:
            glowLayer.shadowColor = NSColor(srgbRed: 0.19, green: 0.85, blue: 0.36, alpha: 1).cgColor
            glowLayer.shadowRadius = 9.5
            rimGradientLayer.colors = [
                NSColor(srgbRed: 0.82, green: 1.0, blue: 0.88, alpha: 0.52).cgColor,
                NSColor(srgbRed: 0.35, green: 0.91, blue: 0.51, alpha: 0.36).cgColor,
                NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 0.28).cgColor
            ]
        case .taskAttention:
            glowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.64, blue: 0.08, alpha: 1).cgColor
            glowLayer.shadowRadius = 10.0
            rimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.92, blue: 0.78, alpha: 0.56).cgColor,
                NSColor(srgbRed: 1.0, green: 0.68, blue: 0.18, alpha: 0.40).cgColor,
                NSColor(srgbRed: 1.0, green: 0.62, blue: 0.04, alpha: 0.30).cgColor
            ]
        case .taskFailed:
            glowLayer.shadowColor = NSColor(srgbRed: 1.0, green: 0.29, blue: 0.25, alpha: 1).cgColor
            glowLayer.shadowRadius = 10.0
            rimGradientLayer.colors = [
                NSColor(srgbRed: 1.0, green: 0.84, blue: 0.82, alpha: 0.54).cgColor,
                NSColor(srgbRed: 1.0, green: 0.38, blue: 0.34, alpha: 0.40).cgColor,
                NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 0.30).cgColor
            ]
        case .unread:
            glowLayer.shadowColor = NSColor.white.cgColor
            glowLayer.shadowRadius = 7.0
            rimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.48).cgColor,
                NSColor.white.withAlphaComponent(0.28).cgColor,
                NSColor.white.withAlphaComponent(0.18).cgColor
            ]
        case .neutral:
            glowLayer.shadowColor = NSColor.white.cgColor
            glowLayer.shadowRadius = 6.5
            rimGradientLayer.colors = [
                NSColor.white.withAlphaComponent(0.46).cgColor,
                NSColor.white.withAlphaComponent(0.26).cgColor,
                NSColor.white.withAlphaComponent(0.16).cgColor
            ]
        }
    }

    private static func glowPeakOpacity(for style: LiquidNotchCanvasView.BubbleOpticalStyle) -> Double {
        switch style {
        case .taskCompleted: 0.36
        case .taskAttention: 0.42
        case .taskFailed: 0.40
        case .unread: 0.20
        case .neutral: 0.18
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
