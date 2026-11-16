import AppKit
import QuickLookThumbnailing

/// Thumbnails for shelf items, cached. Files get a Quick Look preview, falling back to their icon.
@MainActor
final class ShelfThumbnails {

    static let shared = ShelfThumbnails()

    private let cache = NSCache<NSString, NSImage>()

    func image(for item: ShelfItem, resolved: URL?, side: CGFloat) async -> NSImage? {
        guard let url = resolved else { return nil }
        let key = "\(item.id.uuidString)|\(url.path)|\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        var result: NSImage?
        switch item.kind {
        case .file, .folder:
            result = await Self.quickLookThumbnail(for: url, side: side) ?? NSWorkspace.shared.icon(forFile: url.path)
        case .image:
            result = NSImage(contentsOf: url)
        case .url, .text:
            result = nil
        }
        if let result { cache.setObject(result, forKey: key) }
        return result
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
