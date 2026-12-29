import AppKit
import CoreGraphics
import ImageIO
import NotchIslandDomain
import OSLog
import ScreenCaptureKit

/// Samples an opaque top-right strip of the live desktop wallpaper and macOS 26 menu bar backdrop
/// (`windowLayer < 0`, strictly excluding native layer 24/25 status items) so the Rewritten Status Bar
/// seamlessly matches the left menu bar without letting underlying native icons bleed through.
final class MenuBarBackdropService: MenuBarBackdropSampling {
    private let logger = Logger(subsystem: "com.jensen.notchisland", category: "MenuBarBackdrop")

    func sampleRightBarBackdrop(for geometry: ActiveDisplayGeometry) async -> MenuBarBackdropSnapshot {
        let screen = NotchWindowLayout.screen(for: geometry.displayID) ?? NotchWindowLayout.activeScreen()
        let scale = screen?.backingScaleFactor ?? 2
        let isSystemDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let desktopURL = screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }

        if CGPreflightScreenCaptureAccess(),
           let captured = await captureDesktopStripViaSCK(geometry: geometry, scale: scale)
        {
            return captured
        }

        if let cropped = await WallpaperCropWorker.cropRightBarStrip(
            desktopURL: desktopURL,
            geometry: geometry,
            scale: scale,
            isSystemDark: isSystemDark
        ) {
            return MenuBarBackdropSnapshot(
                image: NSImage(cgImage: cropped.image, size: CGSize(width: geometry.rightBarWidth, height: geometry.barHeight)),
                fallbackColor: cropped.averageColor.nsColor,
                tone: MenuBarBackdropTone.fromLuminance(cropped.luminance)
            )
        }

        let fallback: NSColor = isSystemDark
            ? NSColor(white: 0.14, alpha: 1)
            : NSColor(white: 0.90, alpha: 1)
        return MenuBarBackdropSnapshot(
            image: nil,
            fallbackColor: fallback,
            tone: isSystemDark ? .darkBackdropLightInk : .lightBackdropDarkInk
        )
    }

    private func captureDesktopStripViaSCK(
        geometry: ActiveDisplayGeometry,
        scale: CGFloat
    ) async -> MenuBarBackdropSnapshot? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let displayID = CGDirectDisplayID(geometry.displayID)
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
            else { return nil }

            let displayBounds = CGDisplayBounds(scDisplay.displayID)
            let relativeX = max(0, geometry.rightBarMinX - Double(displayBounds.minX))
            let stripWidth = min(geometry.rightBarWidth, Double(displayBounds.width) - relativeX)
            let stripHeight = geometry.barHeight
            guard stripWidth > 4, stripHeight > 4 else { return nil }

            let sourceRect = CGRect(x: relativeX, y: 0, width: stripWidth, height: stripHeight)
            let bgWindows = content.windows.filter { window in
                window.windowLayer < 0 && window.frame.intersects(displayBounds)
            }

            let config = SCStreamConfiguration()
            config.sourceRect = sourceRect
            config.width = max(1, Int((stripWidth * Double(scale)).rounded()))
            config.height = max(1, Int((stripHeight * Double(scale)).rounded()))
            config.showsCursor = false
            config.capturesAudio = false

            // Strategy 1: Composite only desktop & WindowServer top-gradient layers (excludes layer 0..101).
            if !bgWindows.isEmpty {
                let filter = SCContentFilter(display: scDisplay, including: bgWindows)
                if let raw = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                   let analyzed = await WallpaperCropWorker.analyzeCapturedStrip(raw),
                   analyzed.opaqueCoverage >= 0.85
                {
                    return MenuBarBackdropSnapshot(
                        image: NSImage(cgImage: analyzed.image, size: CGSize(width: stripWidth, height: stripHeight)),
                        fallbackColor: analyzed.averageColor.nsColor,
                        tone: MenuBarBackdropTone.fromLuminance(analyzed.luminance)
                    )
                }
            }

            // Strategy 2: Capture the Wallpaper window directly and crop the top-right strip.
            if let wallpaperWindow = bgWindows.first(where: {
                ($0.title ?? "").localizedCaseInsensitiveContains("Wallpaper")
                    || $0.frame.width >= displayBounds.width - 2 && $0.frame.height >= displayBounds.height - 2
            }) {
                let filter = SCContentFilter(desktopIndependentWindow: wallpaperWindow)
                let winConfig = SCStreamConfiguration()
                winConfig.sourceRect = sourceRect
                winConfig.width = config.width
                winConfig.height = config.height
                winConfig.showsCursor = false
                winConfig.ignoreShadowsSingleWindow = true
                if let raw = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: winConfig),
                   let analyzed = await WallpaperCropWorker.analyzeCapturedStrip(raw),
                   analyzed.opaqueCoverage >= 0.85
                {
                    return MenuBarBackdropSnapshot(
                        image: NSImage(cgImage: analyzed.image, size: CGSize(width: stripWidth, height: stripHeight)),
                        fallbackColor: analyzed.averageColor.nsColor,
                        tone: MenuBarBackdropTone.fromLuminance(analyzed.luminance)
                    )
                }
            }
        } catch {
            logger.debug("SCK desktop backdrop capture unavailable: \(error.localizedDescription)")
        }
        return nil
    }
}

private struct RGBTriple: Sendable {
    let r: Double
    let g: Double
    let b: Double

    @MainActor
    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}

private struct StripAnalysis: Sendable {
    let image: CGImage
    let luminance: Double
    let opaqueCoverage: Double
    let averageColor: RGBTriple
}

private nonisolated enum WallpaperCropWorker {
    private static let defaultDesktopPath = "/System/Library/CoreServices/DefaultDesktop.heic"
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

    @concurrent
    static func analyzeCapturedStrip(_ cgImage: CGImage) async -> StripAnalysis? {
        renderAndMeasure(cgImage)
    }

    @concurrent
    static func cropRightBarStrip(
        desktopURL: URL?,
        geometry: ActiveDisplayGeometry,
        scale: CGFloat,
        isSystemDark: Bool
    ) async -> StripAnalysis? {
        let candidates: [URL] = [
            desktopURL?.resolvingSymlinksInPath(),
            URL(fileURLWithPath: defaultDesktopPath).resolvingSymlinksInPath(),
        ].compactMap { $0 }

        var sourceImage: CGImage?
        for candidate in candidates {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue else {
                continue
            }
            if let loaded = loadImage(at: candidate, preferDarkFrame: isSystemDark) {
                sourceImage = loaded
                break
            }
        }
        guard let fullImage = sourceImage else { return nil }

        let imgW = Double(fullImage.width)
        let imgH = Double(fullImage.height)
        let scrW = max(1, geometry.screenFrame.width)
        let scrH = max(1, geometry.screenFrame.height)

        // Match macOS default aspect-fill wallpaper scaling centered on the screen.
        let fillScale = max(scrW / imgW, scrH / imgH)
        let scaledW = imgW * fillScale
        let scaledH = imgH * fillScale
        let offsetX = (scaledW - scrW) * 0.5
        let offsetY = (scaledH - scrH) * 0.5

        let rightRelX = max(0, geometry.rightBarMinX - geometry.screenFrame.x)
        let cropX = (rightRelX + offsetX) / fillScale
        let cropY = offsetY / fillScale
        let cropW = geometry.rightBarWidth / fillScale
        let cropH = geometry.barHeight / fillScale

        let cropRect = CGRect(
            x: max(0, min(imgW - 1, cropX)),
            y: max(0, min(imgH - 1, cropY)),
            width: max(1, min(imgW - cropX, cropW)),
            height: max(1, min(imgH - cropY, cropH))
        ).integral

        guard let cropped = fullImage.cropping(to: cropRect) else { return nil }
        let targetW = max(1, Int((geometry.rightBarWidth * Double(scale)).rounded()))
        let targetH = max(1, Int((geometry.barHeight * Double(scale)).rounded()))
        guard let resized = resizeOpaque(cropped, width: targetW, height: targetH) else { return nil }
        return renderAndMeasure(resized)
    }

    private static func loadImage(at url: URL, preferDarkFrame: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        let frameIndex = (count > 1 && preferDarkFrame) ? min(count - 1, 1) : 0
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldAllowFloat: false,
        ]
        return CGImageSourceCreateImageAtIndex(source, frameIndex, options as CFDictionary)
    }

    private static func resizeOpaque(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue).rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func renderAndMeasure(_ raw: CGImage) -> StripAnalysis? {
        let width = raw.width
        let height = raw.height
        guard width > 0, height > 0 else { return nil }

        let rowBytes = width * 4
        let byteCount = rowBytes * height
        let pixels = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
        pixels.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)

        guard let ctx = CGContext(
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
        ctx.setBlendMode(.copy)
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))

        let ptr = pixels.assumingMemoryBound(to: UInt8.self)
        var sumR: Double = 0
        var sumG: Double = 0
        var sumB: Double = 0
        var opaqueSamples = 0
        var totalSamples = 0

        let stepX = max(1, width / 64)
        let stepY = max(1, height / 16)
        for y in stride(from: 0, to: height, by: stepY) {
            let row = ptr.advanced(by: y * rowBytes)
            for x in stride(from: 0, to: width, by: stepX) {
                let offset = x * 4
                let a = Int(row[offset + 3])
                totalSamples += 1
                if a >= 230 {
                    opaqueSamples += 1
                    sumB += Double(row[offset]) / 255.0
                    sumG += Double(row[offset + 1]) / 255.0
                    sumR += Double(row[offset + 2]) / 255.0
                }
            }
        }

        let coverage = totalSamples > 0 ? Double(opaqueSamples) / Double(totalSamples) : 0
        let denom = Double(max(1, opaqueSamples))
        let avgR = sumR / denom
        let avgG = sumG / denom
        let avgB = sumB / denom
        let luminance = 0.2126 * avgR + 0.7152 * avgG + 0.0722 * avgB

        // Force alpha to 255 across the output buffer so the right bar is strictly opaque (zero ghosting).
        for i in stride(from: 3, to: byteCount, by: 4) {
            ptr[i] = 255
        }

        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: byteCount, releaseData: { _, bytes, _ in
            UnsafeMutableRawPointer(mutating: bytes).deallocate()
        }), let opaqueImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }

        return StripAnalysis(
            image: opaqueImage,
            luminance: luminance,
            opaqueCoverage: coverage,
            averageColor: RGBTriple(r: avgR, g: avgG, b: avgB)
        )
    }
}
