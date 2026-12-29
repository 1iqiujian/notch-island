import AppKit
import NotchIslandDomain
import SwiftUI
import UniformTypeIdentifiers

struct ShelfTabView: View {
    let controller: NotchIslandController
    @State private var shareAnchor = ShareAnchor()

    var body: some View {
        VStack(spacing: 8) {
            if controller.shelfItems.isEmpty {
                emptyDropZone
                    .padding(.horizontal, 22)
            } else {
                shelfActionBar
                    .padding(.horizontal, 22)

                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(minimum: 94), spacing: 8), count: 4),
                        spacing: 8
                    ) {
                        ForEach(controller.shelfItems) { item in
                            ShelfItemCard(item: item, controller: controller)
                                .frame(height: 88)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDrop(of: [.fileURL, .png, .tiff], isTargeted: nil) { providers in
            handleShelfDrop(providers: providers)
        }
    }

    private func handleShelfDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let direct = item as? URL {
                        url = direct
                    } else {
                        url = nil
                    }
                    guard let url else { return }
                    Task { @MainActor in
                        controller.addDroppedFileURLs([url])
                    }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                accepted = true
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage else { return }
                    Task { @MainActor in
                        controller.addDroppedImage(image)
                    }
                }
            }
        }
        return accepted
    }

    private var emptyDropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: controller.isDragHoveringNotch ? "arrow.down.doc.fill" : "tray.and.arrow.down")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(controller.isDragHoveringNotch ? Color.accentColor : Color.white.opacity(0.48))
            Text(controller.isDragHoveringNotch ? "松手即可放入暂存架" : "把文件或截图拖到顶部刘海即可暂存")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
            Text("仅保存文件引用 · 新截系统截图自动入架 · 支持拖出与隔空投送")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            controller.isDragHoveringNotch ? Color.accentColor.opacity(0.14) : Color.white.opacity(0.04),
            in: .rect(cornerRadius: 14)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    controller.isDragHoveringNotch ? Color.accentColor.opacity(0.7) : Color.white.opacity(0.14),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])
                )
        }
    }

    private var shelfActionBar: some View {
        HStack(spacing: 8) {
            Text("\(controller.shelfItems.count) 项 · 可直接按住卡片拖入微信/飞书/访达")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.55))
            Spacer(minLength: 0)
            Button {
                if let view = shareAnchor.view {
                    controller.shareShelfItemsViaAirDrop(controller.shelfItems, from: view)
                }
            } label: {
                Label("AirDrop 全部", systemImage: "airplayaudio")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.36), in: .capsule)
            }
            .buttonStyle(.plain)
            .overlay { ShareAnchorBridge(anchor: shareAnchor) }

            Button("清空未钉选") {
                controller.clearUnpinnedShelfItems()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.09), in: .capsule)
        }
        .frame(height: 28)
    }
}

private struct ShelfItemCard: View {
    let item: ShelfItem
    let controller: NotchIslandController
    @State private var isHovered = false
    @State private var airDropAnchor = ShareAnchor()

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ShelfDraggableFileBridge(
                item: item,
                thumbnail: controller.shelfThumbnail(for: item),
                onDragStateChanged: { controller.setShelfDragOutActive($0) },
                onDoubleClick: { controller.revealShelfItemInFinder(item) }
            )
            .overlay(alignment: .topLeading) {
                if item.origin == .autoScreenshot {
                    Text("截图")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor.opacity(0.85), in: .capsule)
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    Text(item.displayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.72))
                .allowsHitTesting(false)
            }

            if isHovered || item.isPinned {
                HStack(spacing: 3) {
                    cardMiniButton(
                        item.isPinned ? "pin.fill" : "pin",
                        tint: item.isPinned ? Color.accentColor : .white,
                        help: item.isPinned ? "取消钉住" : "钉住（重启保留）"
                    ) { controller.togglePinShelfItem(item) }

                    if isHovered {
                        cardMiniButton("square.and.arrow.up", tint: .white, help: "隔空投送 AirDrop") {
                            if let view = airDropAnchor.view {
                                controller.shareShelfItemsViaAirDrop([item], from: view)
                            }
                        }
                        .overlay { ShareAnchorBridge(anchor: airDropAnchor) }

                        cardMiniButton("doc.on.doc", tint: .white, help: "复制文件路径") {
                            controller.copyShelfItemPath(item)
                        }

                        cardMiniButton("xmark", tint: .white, help: "从暂存架移除") {
                            controller.removeShelfItem(item)
                        }
                    }
                }
                .padding(4)
            }
        }
        .background(Color.white.opacity(isHovered ? 0.12 : 0.06), in: .rect(cornerRadius: 11))
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(
                    item.isPinned ? Color.accentColor.opacity(0.55) : Color.white.opacity(isHovered ? 0.22 : 0.09),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .onHover { isHovered = $0 }
        .help("\(item.fileURL.path)\n按住拖动即可拖出到其他应用，双击在访达定位")
    }

    private func cardMiniButton(_ symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(Color.black.opacity(0.72), in: .circle)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private final class ShareAnchor {
    weak var view: NSView?
}

private struct ShareAnchorBridge: NSViewRepresentable {
    let anchor: ShareAnchor

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughShareAnchorView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

private final class PassThroughShareAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Native `NSDraggingSource` file card so users can drag any staged file or screenshot directly out
/// of the Notch Island into Finder, WeChat, Feishu, Slack, or browsers.
private struct ShelfDraggableFileBridge: NSViewRepresentable {
    let item: ShelfItem
    let thumbnail: NSImage
    let onDragStateChanged: (Bool) -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> ShelfDraggableFileView {
        ShelfDraggableFileView(
            item: item,
            thumbnail: thumbnail,
            onDragStateChanged: onDragStateChanged,
            onDoubleClick: onDoubleClick
        )
    }

    func updateNSView(_ nsView: ShelfDraggableFileView, context: Context) {
        nsView.update(item: item, thumbnail: thumbnail)
    }
}

private final class ShelfDraggableFileView: NSView, NSDraggingSource {
    private var item: ShelfItem
    private let imageView = NSImageView()
    private let onDragStateChanged: (Bool) -> Void
    private let onDoubleClick: () -> Void
    private var mouseDownPoint: CGPoint?
    private var didStartDrag = false

    init(
        item: ShelfItem,
        thumbnail: NSImage,
        onDragStateChanged: @escaping (Bool) -> Void,
        onDoubleClick: @escaping () -> Void
    ) {
        self.item = item
        self.onDragStateChanged = onDragStateChanged
        self.onDoubleClick = onDoubleClick
        super.init(frame: .zero)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.image = thumbnail
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            imageView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ShelfDraggableFileView is created in code") }

    func update(item: ShelfItem, thumbnail: NSImage) {
        self.item = item
        imageView.image = thumbnail
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick()
            return
        }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        didStartDrag = true
        onDragStateChanged(true)

        let dragItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
        let preview = imageView.image ?? NSWorkspace.shared.icon(forFile: item.fileURL.path)
        let previewSize = NSSize(width: 56, height: 56)
        preview.size = previewSize
        dragItem.setDraggingFrame(
            NSRect(x: current.x - 28, y: current.y - 28, width: 56, height: 56),
            contents: preview
        )
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        mouseDownPoint = nil
        didStartDrag = false
        onDragStateChanged(false)
    }
}
