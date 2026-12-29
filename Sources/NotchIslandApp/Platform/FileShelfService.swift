import AppKit
import Darwin
import ImageIO

final class FileShelfService: FileShelfManaging {
    var onAutoCapturedFile: (@MainActor (URL) -> Void)?

    private let files = FileManager.default
    private let thumbnails = NSCache<NSString, NSImage>()
    private let cacheDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NotchIslandShelfCache", isDirectory: true)
    private var sharePicker: NSSharingServicePicker?
    private var screenshotWatcher: (any DispatchSourceFileSystemObject)?
    private var screenshotSetupTask: Task<Void, Never>?
    private var screenshotScan: Task<Void, Never>?
    private var seenScreenshotPaths: Set<String> = []
    private var screenshotGeneration = 0

    init() {
        thumbnails.countLimit = 24
        thumbnails.totalCostLimit = 8 * 1024 * 1024
    }

    func cacheEphemeralImage(_ image: NSImage, suggestedName: String) -> URL? {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:])
        else { return nil }
        let filename = (suggestedName as NSString).lastPathComponent as NSString
        let stem = filename.deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let basename = stem.isEmpty || stem == "." || stem == ".." ? "Image" : stem
        do {
            try files.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let preferred = cacheDirectory.appendingPathComponent("\(basename).png")
            let url = files.fileExists(atPath: preferred.path)
                ? cacheDirectory.appendingPathComponent("\(basename)-\(UUID().uuidString).png")
                : preferred
            try png.write(to: url, options: .atomic)
            return url.standardizedFileURL
        } catch {
            return nil
        }
    }

    func thumbnail(for url: URL, size: CGSize) -> NSImage {
        let dimension = max(size.width, size.height)
        if ScreenshotScanner.imageExtensions.contains(url.pathExtension.lowercased()), dimension.isFinite, dimension > 0 {
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let pixels = Int(min((dimension * scale).rounded(.up), 4096))
            let path = url.standardizedFileURL.path
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let key = "\(path)\n\(pixels)\n\(modified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
            if let thumbnail = thumbnails.object(forKey: key) { return thumbnail }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let image = NSImage(cgImage: thumbnail, size: .zero)
                thumbnails.setObject(image, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
                return image
            }
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func shareViaAirDrop(_ urls: [URL], from view: NSView) -> Bool {
        guard !urls.isEmpty else { return false }
        if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
            service.perform(withItems: urls)
        } else {
            let picker = NSSharingServicePicker(items: urls)
            sharePicker = picker
            picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        }
        return true
    }

    func setAutoCaptureScreenshots(_ enabled: Bool) {
        guard enabled else {
            stopWatchingScreenshots()
            return
        }
        guard screenshotWatcher == nil, screenshotSetupTask == nil else { return }
        let directory = screenshotDirectory()
        let started = Date.now
        screenshotGeneration += 1
        let expectedGen = screenshotGeneration

        // Perform initial Desktop directory listing & open() off the main thread so a macOS TCC
        // Desktop-folder confirmation dialog can never freeze app startup or window presentation.
        screenshotSetupTask = Task(priority: .utility) { [weak self] in
            let setup = await ScreenshotScanner.openDirectory(directory)
            guard !Task.isCancelled, let self, self.screenshotGeneration == expectedGen else {
                if let fd = setup?.descriptor, fd >= 0 { close(fd) }
                return
            }
            self.screenshotSetupTask = nil
            guard let setup else { return }
            self.seenScreenshotPaths = setup.existingPaths

            let descriptor = setup.descriptor
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main
            )
            source.setCancelHandler { close(descriptor) }
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let watcher = self.screenshotWatcher else { return }
                    if watcher.data.contains(.delete) || watcher.data.contains(.rename) {
                        self.stopWatchingScreenshots()
                        return
                    }
                    self.scheduleScreenshotScan(in: directory, since: started)
                }
            }
            self.screenshotWatcher = source
            source.resume()
            self.scheduleScreenshotScan(in: directory, since: started)
        }
    }

    private func screenshotDirectory() -> URL {
        if let location = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
           !location.isEmpty {
            let path = (location as NSString).expandingTildeInPath
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return files.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    private func scheduleScreenshotScan(in directory: URL, since started: Date) {
        screenshotScan?.cancel()
        screenshotScan = Task(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard !Task.isCancelled, let seenPaths = self?.seenScreenshotPaths else { return }
            let screenshots = await ScreenshotScanner.scan(in: directory, since: started, excluding: seenPaths)
            guard !Task.isCancelled, let self else { return }
            self.screenshotScan = nil
            for url in screenshots {
                guard self.screenshotWatcher != nil else { return }
                if self.seenScreenshotPaths.insert(url.path).inserted {
                    self.onAutoCapturedFile?(url)
                }
            }
        }
    }

    func cleanupEphemeralFiles(except retainedPaths: Set<String>) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let urls = try? files.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: Array(keys))
        else { return }
        for url in urls where !retainedPaths.contains(url.standardizedFileURL.path) {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true || values.isSymbolicLink == true
            else { continue }
            try? files.removeItem(at: url)
        }
        thumbnails.removeAllObjects()
    }

    func stop() {
        stopWatchingScreenshots()
        sharePicker = nil
    }

    isolated deinit {
        stopWatchingScreenshots()
    }

    private func stopWatchingScreenshots() {
        screenshotGeneration += 1
        screenshotSetupTask?.cancel()
        screenshotSetupTask = nil
        screenshotScan?.cancel()
        screenshotScan = nil
        screenshotWatcher?.cancel()
        screenshotWatcher = nil
        seenScreenshotPaths.removeAll()
    }
}

private nonisolated enum ScreenshotScanner {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "tiff", "gif"]
    private static let screenshotNames = ["截屏", "屏幕快照", "Screenshot", "Screen Shot"]
    private static let screenshotAttribute = "com.apple.metadata:kMDItemIsScreenCapture"

    struct OpenedDirectory: Sendable {
        let descriptor: Int32
        let existingPaths: Set<String>
    }

    @concurrent
    static func openDirectory(_ directory: URL) async -> OpenedDirectory? {
        guard !Task.isCancelled else { return nil }
        guard let existing = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        guard !Task.isCancelled else { return nil }
        let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        return OpenedDirectory(
            descriptor: descriptor,
            existingPaths: Set(existing.map { $0.standardizedFileURL.path })
        )
    }

    @concurrent
    static func scan(in directory: URL, since started: Date, excluding seenPaths: Set<String>) async -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .creationDateKey]
        guard !Task.isCancelled, let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return [] }
        let now = Date.now
        let oldest = max(started, now.addingTimeInterval(-15))
        var matches: [URL] = []
        for original in urls {
            guard !Task.isCancelled else { return [] }
            guard imageExtensions.contains(original.pathExtension.lowercased()) else { continue }
            let url = original.standardizedFileURL
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), !seenPaths.contains(url.path),
                  let values = try? original.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let created = values.creationDate,
                  created >= oldest, created <= now,
                  screenshotNames.contains(where: { name.localizedCaseInsensitiveContains($0) })
                    || getxattr(url.path, screenshotAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
            else { continue }
            matches.append(url)
        }
        return matches
    }
}
