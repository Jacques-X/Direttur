import AppKit
import UniformTypeIdentifiers

extension NSImage {
    /// The image as PNG data, or nil if it cannot be encoded.
    func pngData() -> Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Turns what was dropped on the shelf into shelf items. Item providers call back on background threads, so
/// nothing here is main-actor isolated; each result hops to the main actor before it touches the store.
enum ShelfIngest {

    static let acceptedTypes: [UTType] = [.fileURL, .url, .image, .plainText]

    /// Adds everything it can understand from the dropped providers. Returns true if at least one was accepted;
    /// the items themselves arrive a moment later, as each provider finishes loading.
    @discardableResult
    static func ingest(_ providers: [NSItemProvider], into store: ShelfStore) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let url = Self.url(from: item) else { return }
                    Task { @MainActor in store.addFile(url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage, let png = image.pngData() else { return }
                    Task { @MainActor in store.addImage(pngData: png) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    guard let url = Self.url(from: item) else { return }
                    Task { @MainActor in
                        if url.isFileURL { store.addFile(url) } else { store.addURL(url) }
                    }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                accepted = true
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let string = object as? NSString else { return }
                    let text = string as String
                    Task { @MainActor in store.addText(text) }
                }
            }
        }
        return accepted
    }

    /// Item providers hand over a URL as `Data`, `NSURL` or `URL` depending on the source.
    static func url(from item: NSSecureCoding?) -> URL? {
        if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil) }
        if let url = item as? URL { return url }
        if let url = item as? NSURL { return url as URL }
        return nil
    }

    /// True when the drag pasteboard holds something the shelf can take.
    static func hasDroppableContent(_ pasteboard: NSPasteboard) -> Bool {
        let accepted: Set<NSPasteboard.PasteboardType> = [
            .fileURL, .URL, .string, .png, .tiff,
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
            NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
        ]
        return (pasteboard.types ?? []).contains { accepted.contains($0) }
    }
}
