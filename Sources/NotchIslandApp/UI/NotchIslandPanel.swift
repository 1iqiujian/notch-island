import AppKit
import NotchIslandDomain
import SwiftUI
import UniformTypeIdentifiers

/// Level-27 borderless non-activating Dynamic Island panel centered on the physical notch (or top-center
/// of an external non-notched display). Dynamically sizes its vertical canvas only while expanded so
/// collapsed and compact states never intercept pointer or drag events below the menu bar band.
final class NotchIslandPanel: NSPanel {
    private weak var controller: NotchIslandController?
    private var canvasView: IslandCanvasContainerView?
    private var shrinkTask: Task<Void, Never>?

    init(controller: NotchIslandController) {
        self.controller = controller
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
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "NotchIsland"

        let hosting = FirstMouseHostingView(rootView: NotchIslandView(controller: controller))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        let container = IslandCanvasContainerView(hosting: hosting, controller: controller)
        canvasView = container
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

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

    func update(geometry: ActiveDisplayGeometry, state: IslandState, preferredDrawerHeight: CGFloat, visible: Bool) {
        guard visible else {
            shrinkTask?.cancel()
            orderOut(nil)
            return
        }

        let maxWidth = min(CGFloat(geometry.screenFrame.width) - 24, NotchWindowLayout.expandedWidth + 48)
        let compactHeight = CGFloat(geometry.barHeight) + NotchWindowLayout.collapsedTopBuffer
        let expandedHeight = preferredDrawerHeight + NotchWindowLayout.drawerShadowSlack

        let screenTopY = CGFloat(geometry.screenFrame.y + geometry.screenFrame.height)
        let centerX = CGFloat(geometry.notchMidX)
        let minX = min(
            max(CGFloat(geometry.screenFrame.x) + 12, centerX - maxWidth / 2),
            CGFloat(geometry.screenFrame.x + geometry.screenFrame.width) - maxWidth - 12
        )

        let targetInteractiveSize = interactiveSize(
            for: state,
            geometry: geometry,
            preferredDrawerHeight: preferredDrawerHeight
        )
        canvasView?.interactiveSize = targetInteractiveSize

        if state.isExpanded {
            shrinkTask?.cancel()
            shrinkTask = nil
            let rect = CGRect(x: minX, y: screenTopY - expandedHeight, width: maxWidth, height: expandedHeight)
            if frame != rect {
                setFrame(rect, display: true)
            }
        } else {
            let collapsedRect = CGRect(x: minX, y: screenTopY - compactHeight, width: maxWidth, height: compactHeight)
            if frame.height > compactHeight + 2 {
                // Delay shrinking until the SwiftUI spring collapse finishes so nothing clips mid-flight.
                shrinkTask?.cancel()
                shrinkTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(320))
                    guard !Task.isCancelled, let self, self.controller?.islandState.isExpanded == false else { return }
                    self.setFrame(collapsedRect, display: true)
                }
            } else if frame != collapsedRect {
                setFrame(collapsedRect, display: true)
            }
        }

        if !isVisible {
            orderFrontRegardless()
        }
    }

    private func interactiveSize(
        for state: IslandState,
        geometry: ActiveDisplayGeometry,
        preferredDrawerHeight: CGFloat
    ) -> CGSize {
        let baseWidth = CGFloat(geometry.notchWidth) + 22
        let barHeight = CGFloat(geometry.barHeight)
        switch state {
        case .collapsed:
            return CGSize(width: baseWidth + 16, height: barHeight + 4)
        case .compactActivity(.hud):
            return CGSize(width: baseWidth + 188, height: barHeight + 4)
        case .compactActivity(.unread):
            return CGSize(width: baseWidth + 132, height: barHeight + 4)
        case .expanded:
            return CGSize(width: NotchWindowLayout.expandedWidth + 16, height: preferredDrawerHeight + 6)
        }
    }
}

/// Hosts the SwiftUI island, constrains hit-testing strictly to the live island silhouette,
/// and registers native AppKit drag-and-drop so dragging files anywhere onto the notch
/// opens the File Shelf immediately at 0ms latency.
private final class IslandCanvasContainerView: NSView {
    private let hosting: NSView
    private weak var controller: NotchIslandController?
    private var trackingArea: NSTrackingArea?
    var interactiveSize: CGSize = CGSize(width: 220, height: 38) {
        didSet { updateTrackingAreaRect() }
    }

    init(hosting: NSView, controller: NotchIslandController) {
        self.hosting = hosting
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hosting)

        registerForDraggedTypes([
            .fileURL,
            .png,
            .tiff,
            .URL,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("IslandCanvasContainerView is created in code")
    }

    private var activeHitRect: CGRect {
        let w = min(bounds.width, interactiveSize.width)
        let h = min(bounds.height, interactiveSize.height)
        return CGRect(x: bounds.midX - w / 2, y: bounds.maxY - h, width: w, height: h)
    }

    override func layout() {
        super.layout()
        hosting.frame = bounds
        updateTrackingAreaRect()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard activeHitRect.contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        updateTrackingAreaRect()
    }

    private func updateTrackingAreaRect() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        guard !bounds.isEmpty else { return }
        let area = NSTrackingArea(
            rect: activeHitRect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        controller?.handleIslandMouseEntered()
    }

    override func mouseExited(with event: NSEvent) {
        controller?.handleIslandMouseExited()
    }

    // MARK: - Drag to File Shelf (0ms auto-expand)

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard hasAcceptableDropContent(sender.draggingPasteboard) else { return [] }
        controller?.handleDragEnteredNotch()
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        hasAcceptableDropContent(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        controller?.handleDragExitedNotch()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        controller?.handleDragExitedNotch()
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        defer { controller?.handleDragExitedNotch() }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty
        {
            controller?.addDroppedFileURLs(urls)
            return true
        }

        if let image = NSImage(pasteboard: pasteboard) {
            controller?.addDroppedImage(image)
            return true
        }
        return false
    }

    private func hasAcceptableDropContent(_ pasteboard: NSPasteboard) -> Bool {
        // Ignore internal grid reorder drags (own-process plainText) so tray reordering never jumps to Shelf.
        if controller?.isGridDragging == true { return false }
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return true
        }
        return pasteboard.canReadItem(withDataConformingToTypes: [UTType.png.identifier, UTType.tiff.identifier])
    }
}
