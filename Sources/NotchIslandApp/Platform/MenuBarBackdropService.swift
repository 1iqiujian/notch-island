import AppKit
import CoreGraphics
import ImageIO
import NotchIslandDomain

/// Samples an opaque top-right strip of the desktop wallpaper purely from `NSWorkspace.desktopImageURL`
/// (zero Screen Recording permission, zero ScreenCaptureKit, zero purple privacy dot) so the Rewritten
/// Status Bar matches the left native menu bar while blocking underlying native icons outside passthrough cutouts.
final class MenuBarBackdropService: MenuBarBackdropSampling {
    func sampleRightBarBackdrop(for geometry: ActiveDisplayGeometry) async -> MenuBarBackdropSnapshot {
        let screen = NotchWindowLayout.screen(for: geometry.displayID) ?? NotchWindowLayout.activeScreen()
        let scale = screen?.backingScaleFactor ?? 2
        let isSystemDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let desktopURL = screen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }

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
    let averageColor: RGBTriple
}

private nonisolated enum WallpaperCropWorker {
    private static let defaultDesktopPath = "/System/Library/CoreServices/DefaultDesktop.heic"
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let bitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    )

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
        var samples = 0

        let stepX = max(1, width / 64)
        let stepY = max(1, height / 16)
        for y in stride(from: 0, to: height, by: stepY) {
            let row = ptr.advanced(by: y * rowBytes)
            for x in stride(from: 0, to: width, by: stepX) {
                let offset = x * 4
                samples += 1
                sumB += Double(row[offset]) / 255.0
                sumG += Double(row[offset + 1]) / 255.0
                sumR += Double(row[offset + 2]) / 255.0
            }
        }

        let denom = Double(max(1, samples))
        let avgR = sumR / denom
        let avgG = sumG / denom
        let avgB = sumB / denom
        let luminance = 0.2126 * avgR + 0.7152 * avgG + 0.0722 * avgB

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
            averageColor: RGBTriple(r: avgR, g: avgG, b: avgB)
        )
    }
}
