import AppKit
import ImageIO
import QuickLookThumbnailing

/// Thumbnails for shelf items, cached. Files get a Quick Look preview, falling back to their icon.
@MainActor
final class ShelfThumbnails {

    static let shared = ShelfThumbnails()

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    /// The thumbnail if it has been made already (the tray shows them at `side` 56), without making it.
    func cachedImage(for item: ShelfItem, resolved: URL?, side: CGFloat) -> NSImage? {
        guard let url = resolved else { return nil }
        return cache.object(forKey: "\(item.id.uuidString)|\(url.path)|\(Int(side))" as NSString)
    }

    func image(for item: ShelfItem, resolved: URL?, side: CGFloat) async -> NSImage? {
        guard let url = resolved else { return nil }
        let key = "\(item.id.uuidString)|\(url.path)|\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        var result: NSImage?
        switch item.kind {
        case .file, .folder:
            result = await Self.quickLookThumbnail(for: url, side: side) ?? NSWorkspace.shared.icon(forFile: url.path)
        case .image:
            result = await Self.downsampled(url, side: side)
        case .url, .text:
            result = nil
        }
        if let result {
            // Cost is the decoded size, so a few big pictures can't crowd out the cache.
            let cost = Int(result.size.width * result.size.height * 4)
            cache.setObject(result, forKey: key, cost: cost)
        }
        return result
    }

    /// A small picture straight from the file: a screenshot is never decoded at full size just for a thumbnail.
    private nonisolated static func downsampled(_ url: URL, side: CGFloat) async -> NSImage? {
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2 }
        return await Task.detached(priority: .utility) { () -> NSImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: side * scale,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }.value
    }

    private nonisolated static func quickLookThumbnail(for url: URL, side: CGFloat) async -> NSImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let request = QLThumbnailGenerator.Request(fileAt: url,
                                                       size: CGSize(width: side, height: side),
                                                       scale: scale,
                                                       representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
    }
}
