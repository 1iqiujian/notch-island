import AppKit
import NotchIslandDomain
import OSLog
import ScreenCaptureKit

/// Purple-pill-free ScreenCaptureKit capture service.
/// Uses cached `SCContentFilter` handles with `SCScreenshotManager.captureImage` instead of
/// persistent `SCStream` so macOS never inserts the 40pt purple screen-sharing pill that would
/// otherwise push wide items like Stats off-screen behind the notch.
final class LiveStripCaptureService: LiveStripCapturing {
    private final class CachedTarget {
        let windowID: CGWindowID
        let filter: SCContentFilter
        let logicalSize: CGSize
        let configuration: SCStreamConfiguration
        var entry: StatusEntry
        var scaleFactor: CGFloat
        var lastHash: UInt64 = 0
        var lastIsDark: Bool?
        var consecutiveFailures = 0

        init(window: SCWindow, entry: StatusEntry, scaleFactor: CGFloat) {
            windowID = window.windowID
            filter = SCContentFilter(desktopIndependentWindow: window)
            logicalSize = window.frame.size
            self.entry = entry
            self.scaleFactor = scaleFactor
            let config = SCStreamConfiguration()
            config.width = max(1, Int((window.frame.width * scaleFactor).rounded()))
            config.height = max(1, Int((window.frame.height * scaleFactor).rounded()))
            config.showsCursor = false
            config.backgroundColor = .clear
            config.ignoreShadowsSingleWindow = true
            configuration = config
        }

        func matches(_ entry: StatusEntry, scale: CGFloat) -> Bool {
            self.entry.pid == entry.pid
                && scaleFactor == scale
                && abs(self.entry.frame.x - entry.frame.x) < 3
                && abs(self.entry.frame.y - entry.frame.y) < 3
                && abs(self.entry.frame.width - entry.frame.width) < 3
                && abs(self.entry.frame.height - entry.frame.height) < 3
        }
    }

    private let logger = Logger(subsystem: "com.jensen.notchisland", category: "LiveStripCapture")
    private var targets: [StatusEntryID: CachedTarget] = [:]
    private var activeEntries: [StatusEntry] = []
    private var scaleFactor: CGFloat = 2
    private var isDarkSurface = false
    private var fastCadence = true
    private var onFrame: (@MainActor (StatusEntryID, NSImage) -> Void)?
    private var loopTask: Task<Void, Never>?
    private var revision = 0
    var onStreamStopped: (@MainActor (StatusEntryID) -> Void)?

    func hasScreenCapturePermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    func requestScreenCapturePermission() {
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(settings)
        }
    }

    func updateActiveStreams(
        entries: [StatusEntry],
        scaleFactor: CGFloat,
        isDarkSurface: Bool,
        fastCadence: Bool,
        onFrame: @escaping @MainActor (StatusEntryID, NSImage) -> Void
    ) async {
        let visible = entries.filter { !$0.isOccludedByNotch }
        guard !visible.isEmpty, hasScreenCapturePermission() else {
            await stopAllStreams()
            return
        }

        revision += 1
        let requestRevision = revision
        let surfaceChanged = self.isDarkSurface != isDarkSurface
        self.activeEntries = visible
        self.scaleFactor = scaleFactor
        self.isDarkSurface = isDarkSurface
        self.fastCadence = fastCadence
        self.onFrame = onFrame

        let desiredByID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        targets = targets.filter { id, target in
            guard let entry = desiredByID[id] else { return false }
            if target.matches(entry, scale: scaleFactor) {
                if surfaceChanged { target.lastIsDark = nil }
                return true
            }
            return false
        }

        let missing = visible.filter { targets[$0.id] == nil }
        if !missing.isEmpty {
            await resolveTargets(for: missing, requestRevision: requestRevision)
            guard requestRevision == revision, !Task.isCancelled else { return }
        }

        await capturePass(requestRevision: requestRevision)
        guard requestRevision == revision, !Task.isCancelled else { return }
        ensureLoopRunning()
    }

    func stopAllStreams() async {
        revision += 1
        loopTask?.cancel()
        loopTask = nil
        targets.removeAll()
        activeEntries.removeAll()
        onFrame = nil
    }

    private func ensureLoopRunning() {
        guard loopTask == nil, !activeEntries.isEmpty else { return }
        let startRevision = revision
        loopTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let self, !self.activeEntries.isEmpty {
                let interval: Duration = self.fastCadence ? .milliseconds(300) : .milliseconds(500)
                let nextTick = clock.now + interval
                do {
                    try await clock.sleep(until: nextTick)
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.activeEntries.isEmpty else { return }
                let passRevision = self.revision
                if self.targets.count < self.activeEntries.count {
                    let missing = self.activeEntries.filter { self.targets[$0.id] == nil }
                    await self.resolveTargets(for: missing, requestRevision: passRevision)
                }
                guard !Task.isCancelled, passRevision == self.revision else { continue }
                await self.capturePass(requestRevision: passRevision)
            }
            if let self, self.revision == startRevision {
                self.loopTask = nil
            }
        }
    }

    private func capturePass(requestRevision: Int) async {
        let dark = isDarkSurface
        for entry in activeEntries {
            guard !Task.isCancelled, requestRevision == revision else { return }
            guard let target = targets[entry.id] else { continue }
            do {
                let raw = try await SCScreenshotManager.captureImage(
                    contentFilter: target.filter,
                    configuration: target.configuration
                )
                guard !Task.isCancelled, requestRevision == revision else { return }
                target.consecutiveFailures = 0

                let prevHash = target.lastHash
                let prevDark = target.lastIsDark
                let result = await LiveStripProcessor.process(
                    rawImage: raw,
                    scaleFactor: target.scaleFactor,
                    isDarkSurface: dark,
                    previousHash: prevHash,
                    previousIsDark: prevDark
                )
                guard !Task.isCancelled, requestRevision == revision else { return }
                guard let result else { continue } // Unchanged pixels: skip UI redraw completely!
                target.lastHash = result.hash
                target.lastIsDark = dark
                onFrame?(entry.id, NSImage(cgImage: result.image, size: result.logicalSize))
            } catch {
                guard !Task.isCancelled, requestRevision == revision else { return }
                target.consecutiveFailures += 1
                logger.debug("Capture failed for window \(target.windowID): \(error.localizedDescription)")
                if target.consecutiveFailures >= 2 {
                    targets.removeValue(forKey: entry.id)
                    onStreamStopped?(entry.id)
                }
            }
        }
    }

    private func resolveTargets(for entries: [StatusEntry], requestRevision: Int) async {
        let windows = await fetchStatusWindows()
        guard requestRevision == revision, !Task.isCancelled else { return }

        let owners = Set(windows.compactMap { $0.owningApplication?.processID })
        let ordered = entries.sorted {
            (owners.contains($0.pid) ? 0 : 1, $0.id) < (owners.contains($1.pid) ? 0 : 1, $1.id)
        }
        for entry in ordered {
            let reserved = Set(targets.values.map(\.windowID))
            let available = windows.filter { !reserved.contains($0.windowID) }
            guard let index = bestWindowIndex(for: entry, in: available) else { continue }
            targets[entry.id] = CachedTarget(window: available[index], entry: entry, scaleFactor: scaleFactor)
        }
    }

    private func fetchStatusWindows() async -> [SCWindow] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return content.windows.filter {
                $0.windowLayer == 25 && $0.frame.width > 0 && $0.frame.height > 0 && $0.frame.height <= 45
            }
        } catch {
            logger.debug("Could not list shareable windows: \(error.localizedDescription)")
            return []
        }
    }

    private func bestWindowIndex(for entry: StatusEntry, in windows: [SCWindow]) -> Int? {
        let width = CGFloat(entry.frame.width)
        let minX = CGFloat(entry.frame.x)
        let midX = minX + width / 2
        let maxX = minX + width
        let midY = CGFloat(entry.frame.y + entry.frame.height / 2)
        var bestIndex: Int?
        var bestScore = (-1, -CGFloat.infinity, -CGFloat.infinity, -CGFloat.infinity)
        for (index, window) in windows.enumerated() {
            let frame = window.frame
            let distance = abs(frame.midX - midX)
            let overlap = min(frame.maxX, maxX) - max(frame.minX, minX)
            let exactOwner = window.owningApplication?.processID == entry.pid
            // On macOS 26, visible layer-25 status bar windows are hosted under ControlCenter.
            guard exactOwner || window.owningApplication?.bundleIdentifier == "com.apple.controlcenter",
                  abs(frame.midY - midY) <= max(10, entry.frame.height / 2),
                  overlap > 0, distance <= max(24, width * 0.4), frame.width >= width * 0.65
            else { continue }
            let score = (exactOwner ? 1 : 0, overlap, -abs(frame.width - width), -distance)
            if score > bestScore {
                bestIndex = index
                bestScore = score
            }
        }
        return bestIndex
    }
}

private nonisolated enum LiveStripProcessor {
    struct ProcessedFrame: Sendable {
        let image: CGImage
        let logicalSize: CGSize
        let hash: UInt64
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

    @concurrent
    static func process(
        rawImage: CGImage,
        scaleFactor: CGFloat,
        isDarkSurface: Bool,
        previousHash: UInt64,
        previousIsDark: Bool?
    ) async -> ProcessedFrame? {
        let width = rawImage.width
        let height = rawImage.height
        guard width > 0, height > 0 else { return nil }

        let rowBytes = width * 4
        let byteCount = rowBytes * height
        let pixels = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        // Zero-initialize allocated buffer so recycled heap memory never bleeds previous frames under alpha pixels.
        pixels.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
        guard let context = CGContext(
            data: pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            pixels.deallocate()
            return nil
        }
        context.setBlendMode(.copy)
        context.draw(rawImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let ptr = pixels.assumingMemoryBound(to: UInt8.self)
        let hash = fastHash(ptr, byteCount: byteCount)
        if previousIsDark == isDarkSurface && hash == previousHash {
            pixels.deallocate()
            return nil
        }

        if let avg = neutralLuminance(ptr, width: width, height: height, rowBytes: rowBytes),
           needsInversion(avg, isDarkSurface: isDarkSurface) {
            invertNeutrals(ptr, width: width, height: height, rowBytes: rowBytes)
        }

        let trimBounds = horizontalInkBounds(ptr, width: width, height: height, rowBytes: rowBytes)

        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: byteCount, releaseData: {
            _, bytes, _ in UnsafeMutableRawPointer(mutating: bytes).deallocate()
        }) else {
            pixels.deallocate()
            return nil
        }
        guard let fullOutput = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
            space: colorSpace, bitmapInfo: bitmapInfo, provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent
        ) else {
            return nil
        }

        let safeScale = max(1, scaleFactor)
        if let trimBounds, trimBounds.width < width {
            let cropRect = CGRect(x: trimBounds.minX, y: 0, width: trimBounds.width, height: height)
            if let cropped = fullOutput.cropping(to: cropRect) {
                let logical = CGSize(
                    width: CGFloat(cropped.width) / safeScale,
                    height: CGFloat(cropped.height) / safeScale
                )
                return ProcessedFrame(image: cropped, logicalSize: logical, hash: hash)
            }
        }

        let logical = CGSize(width: CGFloat(width) / safeScale, height: CGFloat(height) / safeScale)
        return ProcessedFrame(image: fullOutput, logicalSize: logical, hash: hash)
    }

    /// Trims wasted transparent left/right margins from status bar windows (such as Stats)
    /// so live strips stay compact and render at crisp native font size without shrinking.
    private static func horizontalInkBounds(
        _ pixels: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int
    ) -> (minX: Int, width: Int)? {
        var minX = width
        var maxX = -1
        for y in 0..<height {
            let row = pixels.advanced(by: y * rowBytes)
            for x in 0..<width {
                if row[x * 4 + 3] >= 12 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                }
            }
        }
        guard maxX >= minX else { return nil }
        let pad = 4 // ~2pt crisp margin at 2x Retina
        let left = max(0, minX - pad)
        let right = min(width - 1, maxX + pad)
        let trimmedWidth = right - left + 1
        guard trimmedWidth >= 16 else { return nil }
        return (left, trimmedWidth)
    }

    private static func fastHash(_ ptr: UnsafePointer<UInt8>, byteCount: Int) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        var i = 0
        while i + 8 <= byteCount {
            let word = UnsafeRawPointer(ptr.advanced(by: i)).loadUnaligned(as: UInt64.self)
            h ^= word
            h &*= 1099511628211
            i += 8
        }
        while i < byteCount {
            h ^= UInt64(ptr[i])
            h &*= 1099511628211
            i += 1
        }
        return h
    }

    private static func needsInversion(_ luminance: Int, isDarkSurface: Bool) -> Bool {
        isDarkSurface ? luminance < 97 : luminance > 158
    }

    private static func isNeutral(_ blue: Int, _ green: Int, _ red: Int, alpha: Int) -> Bool {
        (max(blue, green, red) - min(blue, green, red)) * 100 <= alpha * 12
    }

    private static func neutralLuminance(
        _ pixels: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int
    ) -> Int? {
        var weightedLuminance = 0
        var weight = 0
        for y in stride(from: 0, to: height, by: 2) {
            let row = pixels.advanced(by: y * rowBytes)
            for x in stride(from: 0, to: width, by: 2) {
                let offset = x * 4
                let alpha = Int(row[offset + 3])
                guard alpha >= 32 else { continue }
                let blue = Int(row[offset])
                let green = Int(row[offset + 1])
                let red = Int(row[offset + 2])
                guard isNeutral(blue, green, red, alpha: alpha) else { continue }
                weightedLuminance += 19 * blue + 183 * green + 54 * red
                weight += alpha
            }
        }
        return weight > 0 ? weightedLuminance * 255 / (weight * 256) : nil
    }

    private static func invertNeutrals(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, rowBytes: Int) {
        for y in 0..<height {
            let row = pixels.advanced(by: y * rowBytes)
            for x in 0..<width {
                let offset = x * 4
                let alpha = Int(row[offset + 3])
                guard alpha > 0 else { continue }
                let blue = Int(row[offset])
                let green = Int(row[offset + 1])
                let red = Int(row[offset + 2])
                guard max(blue, green, red) <= alpha, isNeutral(blue, green, red, alpha: alpha) else { continue }
                // Subtract from premultiplied alpha to keep crisp antialiased edges intact.
                row[offset] = UInt8(alpha - blue)
                row[offset + 1] = UInt8(alpha - green)
                row[offset + 2] = UInt8(alpha - red)
            }
        }
    }
}
