import AppKit
import NotchIslandDomain
import QuartzCore
import SwiftUI

/// Level-26 transparent-capable overlay covering the Rewritten Status Bar to the right of the notch.
/// Paints an opaque wallpaper-matched backdrop everywhere EXCEPT inside active `RightBarCutout` holes,
/// where alpha is 0 and `hitTest` returns `nil` so underlying Layer-25 third-party Live Strips
/// (Stats, Surge, Clash, RunCat, etc.) shine through at native 120Hz sharpness with zero Screen Recording.
final class RightStatusBarPanel: NSPanel {
    private weak var controller: NotchIslandController?
    private let containerView: RightBarCutoutContainerView

    init(controller: NotchIslandController) {
        self.controller = controller
        let hosting = FirstMouseHostingView(rootView: RightStatusBarView(controller: controller))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        self.containerView = RightBarCutoutContainerView(hosting: hosting)

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Must set isFloatingPanel before level: AppKit's setter resets level to .floating (3).
        isFloatingPanel = true
        level = NotchWindowLayout.rightBarLevel
        becomesKeyOnlyIfNeeded = true
        // Non-opaque clear window allows even-odd masked cutouts to pass both pixels and clicks straight through.
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIslandRightBar"
        contentView = containerView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func update(
        geometry: ActiveDisplayGeometry,
        backdropImage: NSImage?,
        fallbackColor: NSColor,
        solidBlackMode: Bool,
        cutouts: [RightBarCutout],
        visible: Bool
    ) {
        guard visible, geometry.rightBarWidth > 20 else {
            orderOut(nil)
            return
        }
        let rect = CGRect(
            x: geometry.rightBarMinX,
            y: geometry.barMinY,
            width: geometry.rightBarWidth,
            height: geometry.barHeight
        )
        if frame != rect {
            setFrame(rect, display: true)
        }
        containerView.updateBackdrop(
            image: backdropImage,
            fallbackColor: fallbackColor,
            solidBlackMode: solidBlackMode,
            cutouts: cutouts
        )
        if !isVisible {
            orderFrontRegardless()
        }
    }
}

private final class RightBarCutoutContainerView: NSView {
    private let hosting: NSView
    private let backdropLayer = CALayer()
    private let maskLayer = CAShapeLayer()
    private var cutouts: [RightBarCutout] = []

    init(hosting: NSView) {
        self.hosting = hosting
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        backdropLayer.contentsGravity = .resizeAspectFill
        backdropLayer.masksToBounds = true
        maskLayer.fillRule = .evenOdd
        backdropLayer.mask = maskLayer
        layer?.addSublayer(backdropLayer)

        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RightBarCutoutContainerView is created in code") }

    func updateBackdrop(
        image: NSImage?,
        fallbackColor: NSColor,
        solidBlackMode: Bool,
        cutouts: [RightBarCutout]
    ) {
        self.cutouts = cutouts
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if solidBlackMode {
            backdropLayer.contents = nil
            backdropLayer.backgroundColor = NSColor.black.cgColor
        } else if let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            backdropLayer.contents = cgImage
            backdropLayer.backgroundColor = fallbackColor.cgColor
        } else {
            backdropLayer.contents = nil
            backdropLayer.backgroundColor = fallbackColor.cgColor
        }
        updateMaskPath()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.frame = bounds
        hosting.frame = bounds
        updateMaskPath()
        CATransaction.commit()
    }

    private func updateMaskPath() {
        guard !bounds.isEmpty else {
            maskLayer.path = nil
            return
        }
        let path = CGMutablePath()
        path.addRect(bounds)
        for cutout in cutouts {
            let x = max(0, min(bounds.width, CGFloat(cutout.localMinX)))
            let w = max(0, min(bounds.width - x, CGFloat(cutout.localWidth)))
            guard w > 1 else { continue }
            path.addRect(CGRect(x: x, y: 0, width: w, height: bounds.height))
        }
        maskLayer.path = path
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for cutout in cutouts {
            if local.x >= CGFloat(cutout.localMinX) && local.x <= CGFloat(cutout.localMaxX) {
                // Click-through: let pointer hover, left-click, right-click, and popovers reach the native Layer-25 item.
                return nil
            }
        }
        return hosting.hitTest(local)
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
