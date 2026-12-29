import AppKit
import SwiftUI

/// Native AppKit NSDraggingSource pill (dark OLED themed) that drags `Bundle.main.bundleURL`
/// directly into macOS System Settings Accessibility and Screen Recording lists.
struct DraggableAppChip: NSViewRepresentable {
    let subtitle: String
    let compact: Bool
    let onRevealInFinder: () -> Void

    func makeNSView(context: Context) -> DraggableAppChipView {
        DraggableAppChipView(subtitle: subtitle, compact: compact, onRevealInFinder: onRevealInFinder)
    }

    func updateNSView(_ nsView: DraggableAppChipView, context: Context) {
        nsView.update(subtitle: subtitle, compact: compact, onRevealInFinder: onRevealInFinder)
    }
}

final class DraggableAppChipView: NSView, NSDraggingSource {
    private var subtitle: String
    private var compact: Bool
    private var onRevealInFinder: () -> Void
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: CGPoint?
    private var didStartDrag = false
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let subtitleField = NSTextField(labelWithString: "")
    private let gripView = NSImageView()

    init(subtitle: String, compact: Bool, onRevealInFinder: @escaping () -> Void) {
        self.subtitle = subtitle
        self.compact = compact
        self.onRevealInFinder = onRevealInFinder
        super.init(frame: .zero)
        wantsLayer = true
        setupSubviews()
        applyContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DraggableAppChipView is created in code") }

    func update(subtitle: String, compact: Bool, onRevealInFinder: @escaping () -> Void) {
        self.subtitle = subtitle
        self.compact = compact
        self.onRevealInFinder = onRevealInFinder
        applyContent()
    }

    private func setupSubviews() {
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleField.font = .systemFont(ofSize: 11, weight: .semibold)
        titleField.textColor = .white
        titleField.lineBreakMode = .byTruncatingTail
        titleField.translatesAutoresizingMaskIntoConstraints = false

        subtitleField.font = .systemFont(ofSize: 9.5, weight: .regular)
        subtitleField.textColor = NSColor.white.withAlphaComponent(0.55)
        subtitleField.lineBreakMode = .byTruncatingTail
        subtitleField.translatesAutoresizingMaskIntoConstraints = false

        let gripConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        gripView.image = NSImage(systemSymbolName: "hand.draw", accessibilityDescription: "拖拽")?.withSymbolConfiguration(gripConfig)
        gripView.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        gripView.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView(views: [titleField, subtitleField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [iconView, textStack, NSView(), gripView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            gripView.widthAnchor.constraint(equalToConstant: 16),
            gripView.heightAnchor.constraint(equalToConstant: 16),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
    }

    private func applyContent() {
        let appURL = Bundle.main.bundleURL
        let appIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        appIcon.size = NSSize(width: 48, height: 48)
        iconView.image = appIcon
        titleField.stringValue = compact ? subtitle : appURL.lastPathComponent
        subtitleField.stringValue = compact ? "点击可在访达定位" : subtitle
        toolTip = "按住拖到系统设置列表中松手即可添加；单击可在访达中显示 \(appURL.lastPathComponent)"
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)

        let fillColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.24)
            : NSColor.white.withAlphaComponent(0.06)
        fillColor.setFill()
        path.fill()

        let strokeColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.75)
            : NSColor.white.withAlphaComponent(0.22)
        strokeColor.setStroke()
        path.lineWidth = 1
        let dash: [CGFloat] = [3.5, 2.5]
        path.setLineDash(dash, count: dash.count, phase: 0)
        path.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
    }

    override func cursorUpdate(with event: NSEvent) {
        if isHovered { NSCursor.openHand.set() } else { super.cursorUpdate(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }
        didStartDrag = true

        let appURL = Bundle.main.bundleURL as NSURL
        let item = NSDraggingItem(pasteboardWriter: appURL)
        let dragImage = NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
        dragImage.size = NSSize(width: 48, height: 48)
        item.setDraggingFrame(NSRect(x: current.x - 24, y: current.y - 24, width: 48, height: 48), contents: dragImage)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDrag = didStartDrag
        mouseDownPoint = nil
        didStartDrag = false
        if isHovered { NSCursor.openHand.set() } else { NSCursor.arrow.set() }
        if !wasDrag { onRevealInFinder() }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        mouseDownPoint = nil
        didStartDrag = false
        NSCursor.arrow.set()
    }
}
