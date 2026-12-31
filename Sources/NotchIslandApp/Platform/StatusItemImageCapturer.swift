import AppKit
import CoreGraphics
import NotchIslandDomain
import OSLog

// MARK: - CoreGraphics Private Shims (Verified on macOS 26.5.2 Tahoe)

@_silgen_name("CGSMainConnectionID")
private nonisolated func notchCGSMainConnectionID() -> Int32

@_silgen_name("CGSSetConnectionProperty")
private nonisolated func notchCGSSetConnectionProperty(
    _ cid: Int32,
    _ targetCID: Int32,
    _ key: CFString,
    _ value: CFTypeRef
) -> CGError

@_silgen_name("CGSGetScreenRectForWindow")
private nonisolated func notchCGSGetScreenRectForWindow(
    _ cid: Int32,
    _ wid: CGWindowID,
    _ outRect: inout CGRect
) -> CGError

@_silgen_name("CGWindowListCreateImageFromArray")
private nonisolated func notchCGWindowListCreateImageFromArray(
    _ screenBounds: CGRect,
    _ windowArray: CFArray,
    _ imageOption: CGWindowImageOption
) -> Unmanaged<CGImage>?

/// Shared CoreGraphics / SkyLight window-server helpers verified on macOS 26.5.2.
/// Kept minimal and isolated in one file so private symbol usage stays auditable.
nonisolated enum MenuBarWindowServer {
    private static let logger = Logger(subsystem: "com.jensen.notchisland", category: "WindowServer")

    /// Enables `CGDisplayHideCursor` / `CGDisplayShowCursor` from a non-activating `.accessory` app.
    static func enableBackgroundCursorControl() {
        let cid = notchCGSMainConnectionID()
        let result = notchCGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        if result != .success {
            logger.debug("SetsCursorInBackground returned \(result.rawValue)")
        }
    }

    static func hideCursor() {
        _ = CGDisplayHideCursor(CGMainDisplayID())
    }

    static func showCursor() {
        _ = CGDisplayShowCursor(CGMainDisplayID())
    }

    /// Sub-millisecond screen-coordinate bounds query directly from WindowServer (avoids AX IPC lag).
    static func screenRect(for windowID: CGWindowID) -> CGRect? {
        var rect = CGRect.zero
        let result = notchCGSGetScreenRectForWindow(notchCGSMainConnectionID(), windowID, &rect)
        guard result == .success, !rect.isNull, !rect.isEmpty else { return nil }
        return rect
    }

    /// Captures a composite image of one or more Layer-25 windows (including off-screen items behind
    /// our wide separator, which `ScreenCaptureKit` cannot capture directly on macOS 26).
    static func captureWindows(
        _ windowIDs: [CGWindowID],
        screenBounds: CGRect = .null,
        option: CGWindowImageOption = [.boundsIgnoreFraming, .bestResolution]
    ) -> CGImage? {
        guard !windowIDs.isEmpty else { return nil }
        var pointers: [UnsafeRawPointer?] = windowIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(kCFAllocatorDefault, &pointers, pointers.count, nil) else {
            return nil
        }
        return notchCGWindowListCreateImageFromArray(screenBounds, array, option)?.takeRetainedValue()
    }
}

/// On-demand pixel capturer for real macOS status bar icons (Option B):
/// - Zero capture while collapsed (0% idle CPU, no persistent purple recording dot).
/// - Single composite capture on drawer expand + individual fallback for reliability.
/// - Automatic dark-monochrome contrast lift so black template icons from light wallpapers stay
///   crisp white on Notch Island's pure-black obsidian drawer, while colorful icons stay untouched.
final class StatusItemImageCapturer: StatusItemImageCapturing {
    func isScreenCaptureTrusted() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        // Fallback probe (Ice macOS 26 pattern): non-own Layer-25 windows expose kCGWindowName
        // only when Screen Recording permission is granted.
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in windows {
            guard (w[kCGWindowLayer as String] as? Int) == 25,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID
            else { continue }
            if let name = w[kCGWindowName as String] as? String, !name.isEmpty {
                return true
            }
        }
        return false
    }

    func captureImages(for entries: [StatusEntry], scale: CGFloat) async -> [StatusEntryID: NSImage] {
        guard isScreenCaptureTrusted(), !entries.isEmpty else { return [:] }
        let safeScale = max(1.0, scale)
        let captured = await StatusImageCaptureWorker.captureAll(entries: entries, scale: safeScale)
        var result: [StatusEntryID: NSImage] = [:]
        result.reserveCapacity(captured.count)
        for (id, item) in captured {
            result[id] = NSImage(cgImage: item.cgImage, size: item.pointSize)
        }
        return result
    }

    func captureImage(for entry: StatusEntry, scale: CGFloat) async -> NSImage? {
        guard isScreenCaptureTrusted() else { return nil }
        let safeScale = max(1.0, scale)
        guard let item = await StatusImageCaptureWorker.captureSingle(entry: entry, scale: safeScale) else {
            return nil
        }
        return NSImage(cgImage: item.cgImage, size: item.pointSize)
    }
}

private struct CapturedIconPayload: @unchecked Sendable {
    let cgImage: CGImage
    let pointSize: NSSize
}

private nonisolated enum StatusImageCaptureWorker {
    private struct MatchedWindow: Sendable {
        let entry: StatusEntry
        let wid: CGWindowID
        let rect: CGRect
    }

    @concurrent
    static func captureAll(entries: [StatusEntry], scale: CGFloat) async -> [StatusEntryID: CapturedIconPayload] {
        guard !Task.isCancelled else { return [:] }
        let matched = matchEntriesToWindows(entries)
        guard !matched.isEmpty else { return [:] }

        var output: [StatusEntryID: CapturedIconPayload] = [:]
        output.reserveCapacity(matched.count)

        // Split into tight spatial clusters (hidden off-screen strip vs visible right-bar strip)
        // so we never allocate a ~5,400pt-wide composite spanning the empty 10,000pt separator gap.
        let hiddenCluster = matched.filter { $0.rect.minX < 0 }
        let visibleCluster = matched.filter { $0.rect.minX >= 0 }
        for cluster in [hiddenCluster, visibleCluster] where !cluster.isEmpty {
            guard !Task.isCancelled else { return output }
            captureCluster(cluster, scale: scale, into: &output)
        }

        return output
    }

    private static func captureCluster(
        _ cluster: [MatchedWindow],
        scale: CGFloat,
        into output: inout [StatusEntryID: CapturedIconPayload]
    ) {
        var fallback: [MatchedWindow] = []

        if cluster.count > 1 {
            var boundsUnion = CGRect.null
            var windowIDs: [CGWindowID] = []
            windowIDs.reserveCapacity(cluster.count)
            for item in cluster {
                boundsUnion = boundsUnion.union(item.rect)
                windowIDs.append(item.wid)
            }

            if boundsUnion.width <= 1_200,
               let composite = MenuBarWindowServer.captureWindows(windowIDs),
               abs(CGFloat(composite.width) - boundsUnion.width * scale) <= 2.0
            {
                for item in cluster {
                    guard !Task.isCancelled else { return }
                    let cropRect = CGRect(
                        x: ((item.rect.origin.x - boundsUnion.origin.x) * scale).rounded(),
                        y: ((item.rect.origin.y - boundsUnion.origin.y) * scale).rounded(),
                        width: (item.rect.width * scale).rounded(),
                        height: (item.rect.height * scale).rounded()
                    )
                    if let cropped = composite.cropping(to: cropRect),
                       let processed = processCapturedIcon(cropped)
                    {
                        output[item.entry.id] = CapturedIconPayload(
                            cgImage: processed,
                            pointSize: NSSize(
                                width: CGFloat(processed.width) / scale,
                                height: CGFloat(processed.height) / scale
                            )
                        )
                    } else {
                        fallback.append(item)
                    }
                }
            } else {
                fallback = cluster
            }
        } else {
            fallback = cluster
        }

        // Individual capture fallback for single-item clusters or excluded windows.
        for item in fallback {
            guard !Task.isCancelled else { return }
            if let image = MenuBarWindowServer.captureWindows([item.wid]),
               let processed = processCapturedIcon(image)
            {
                output[item.entry.id] = CapturedIconPayload(
                    cgImage: processed,
                    pointSize: NSSize(
                        width: CGFloat(processed.width) / scale,
                        height: CGFloat(processed.height) / scale
                    )
                )
            }
        }
    }

    @concurrent
    static func captureSingle(entry: StatusEntry, scale: CGFloat) async -> CapturedIconPayload? {
        guard !Task.isCancelled else { return nil }
        let liveFrame = liveAXFrame(for: entry) ?? entry.frame
        let refreshedEntry = StatusEntry(
            id: entry.id,
            pid: entry.pid,
            bundleIdentifier: entry.bundleIdentifier,
            appBundlePath: entry.appBundlePath,
            appName: entry.appName,
            itemIndex: entry.itemIndex,
            axIdentifier: entry.axIdentifier,
            axTitle: entry.axTitle,
            axDescription: entry.axDescription,
            frame: liveFrame,
            isOccludedByNotch: entry.isOccludedByNotch,
            isSystemItem: entry.isSystemItem,
            hasNativeMenu: entry.hasNativeMenu
        )
        guard let matched = matchEntriesToWindows([refreshedEntry]).first else { return nil }
        guard let image = MenuBarWindowServer.captureWindows([matched.wid]),
              let processed = processCapturedIcon(image)
        else { return nil }
        return CapturedIconPayload(
            cgImage: processed,
            pointSize: NSSize(
                width: CGFloat(processed.width) / scale,
                height: CGFloat(processed.height) / scale
            )
        )
    }

    /// Reads the current live AX frame for a single entry's PID (~0.5ms) so post-click icon
    /// re-capture finds the exact Layer-25 window even while temporarily teleported to the right bar.
    private static func liveAXFrame(for entry: StatusEntry) -> EntryRect? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(entry.pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &barRef) == .success,
              let barVal = barRef,
              CFGetTypeID(barVal) == AXUIElementGetTypeID()
        else { return nil }
        let bar = unsafeDowncast(barVal, to: AXUIElement.self)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let items = childrenRef as? [AXUIElement]
        else { return nil }

        let target: AXUIElement?
        if !entry.axIdentifier.isEmpty {
            target = items.first { item in
                var idRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(item, kAXIdentifierAttribute as CFString, &idRef) == .success,
                      let rawID = idRef as? String
                else { return false }
                return rawID.trimmingCharacters(in: .whitespacesAndNewlines) == entry.axIdentifier
            }
        } else {
            target = items.indices.contains(entry.itemIndex) ? items[entry.itemIndex] : nil
        }
        guard let item = target else { return nil }
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = sizeRef, CFGetTypeID(sizeVal) == AXValueGetTypeID()
        else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &pt),
              AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &sz),
              pt.x.isFinite, pt.y.isFinite, sz.width > 0, sz.height > 0
        else { return nil }
        return EntryRect(x: pt.x, y: pt.y, width: sz.width, height: sz.height)
    }

    private static func matchEntriesToWindows(_ entries: [StatusEntry]) -> [MatchedWindow] {
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        var records: [(wid: CGWindowID, rect: CGRect)] = []
        records.reserveCapacity(32)

        for w in windows {
            guard (w[kCGWindowLayer as String] as? Int) == 25,
                  let widNum = w[kCGWindowNumber as String] as? UInt32,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  y >= -4, y < 60, width >= 10, width < 1000, height >= 16, height <= 46
            else { continue }
            let wid = CGWindowID(widNum)
            let liveRect = MenuBarWindowServer.screenRect(for: wid) ?? CGRect(x: x, y: y, width: width, height: height)
            guard liveRect.width >= 10, liveRect.width < 1000, liveRect.height >= 16, liveRect.height <= 46 else {
                continue
            }
            records.append((wid: wid, rect: liveRect))
        }

        var usedWIDs: Set<CGWindowID> = []
        var matched: [MatchedWindow] = []
        matched.reserveCapacity(entries.count)

        for entry in entries where entry.frame.y >= -4 && entry.frame.y < 60 {
            let targetMidX = CGFloat(entry.frame.x + entry.frame.width / 2)
            guard let best = records
                .filter({ !usedWIDs.contains($0.wid) && abs($0.rect.midX - targetMidX) <= 10 })
                .min(by: { abs($0.rect.midX - targetMidX) < abs($1.rect.midX - targetMidX) })
            else { continue }
            usedWIDs.insert(best.wid)
            matched.append(MatchedWindow(entry: entry, wid: best.wid, rect: best.rect))
        }
        return matched
    }

    /// Single-pass transparency filter, obsidian-backdrop contrast lift, and backing-store detachment:
    /// draws the tile ONCE into a compact tightly-sized RGBA buffer so cropped tiles never retain the
    /// parent composite `CGImage` and dark monochrome icons invert cleanly to crisp white.
    private static func processCapturedIcon(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var hasVisiblePixel = false
        var weightedLuma: Double = 0
        var weightedChroma: Double = 0
        var totalAlpha: Double = 0

        let pixelCount = width * height
        for idx in 0..<pixelCount {
            let offset = idx * 4
            let alphaByte = buffer[offset + 3]
            if alphaByte >= 16 {
                hasVisiblePixel = true
            }
            guard alphaByte >= 24 else { continue }
            let a = Double(alphaByte)
            let invA = 1.0 / a
            let r = min(1.0, Double(buffer[offset]) * invA)
            let g = min(1.0, Double(buffer[offset + 1]) * invA)
            let b = min(1.0, Double(buffer[offset + 2]) * invA)
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let chroma = max(r, max(g, b)) - min(r, min(g, b))
            let weight = a / 255.0
            weightedLuma += luma * weight
            weightedChroma += chroma * weight
            totalAlpha += weight
        }

        guard hasVisiblePixel else { return nil }

        if totalAlpha > 0 {
            let meanLuma = weightedLuma / totalAlpha
            let meanChroma = weightedChroma / totalAlpha
            if StatusIconContrastPolicy.shouldInvertForDarkBackdrop(
                meanLuminance: meanLuma,
                meanChroma: meanChroma
            ) {
                // Invert premultiplied RGB: for premultiplied channel c = raw * a, inverted channel is (a - c).
                for idx in 0..<pixelCount {
                    let offset = idx * 4
                    let a = buffer[offset + 3]
                    guard a > 0 else { continue }
                    buffer[offset] = a >= buffer[offset] ? (a - buffer[offset]) : 0
                    buffer[offset + 1] = a >= buffer[offset + 1] ? (a - buffer[offset + 1]) : 0
                    buffer[offset + 2] = a >= buffer[offset + 2] ? (a - buffer[offset + 2]) : 0
                }
            }
        }

        return ctx.makeImage()
    }
}
