import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What kind of file was dragged, which decides what the ring offers.
enum FileFamily: Equatable {
    case image, pdf, document, video, audio, other

    static let documentTypes: [UTType] = {
        let types: [UTType?] = [
            .rtf, .rtfd, .html, .plainText,
            UTType("org.openxmlformats.wordprocessingml.document"),
            UTType("com.microsoft.word.doc"),
            UTType("org.oasis-open.opendocument.text"),
        ]
        return types.compactMap { $0 }
    }()

    static func of(_ url: URL) -> FileFamily {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return .other }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if documentTypes.contains(where: { type.conforms(to: $0) }) { return .document }
        return .other
    }

    /// The family several files share, or `.other` when they are mixed.
    static func of(_ urls: [URL]) -> FileFamily {
        let families = Set(urls.map { of($0) })
        return families.count == 1 ? families.first! : .other
    }
}

/// A format the ring can convert to.
enum ConvertTarget: String, CaseIterable, Identifiable {
    case jpg, png, heic, webp, avif, tiff, bmp, gif, pdf, txt, docx, rtf, html, odt, mp4, mov, m4a, wav, aiff

    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
    var fileExtension: String { rawValue }

    /// The image type ImageIO writes for this target, if it is an image format.
    var imageType: UTType? {
        switch self {
        case .jpg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .webp: return .webP
        case .avif: return UTType("public.avif")
        case .tiff: return .tiff
        case .bmp: return .bmp
        case .gif: return .gif
        default: return nil
        }
    }

    /// Image formats this Mac can write (WebP and AVIF depend on the macOS version).
    static let writableImageTypes: Set<String> = {
        let ids = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return Set(ids)
    }()

    var isAvailable: Bool {
        guard let type = imageType else { return true }
        return Self.writableImageTypes.contains(type.identifier)
    }

    /// True when converting `url` to this target would only copy it.
    func isSameFormat(as url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        switch self {
        case .jpg: return ext == "jpg" || ext == "jpeg"
        case .tiff: return ext == "tif" || ext == "tiff"
        case .html: return ext == "htm" || ext == "html"
        case .aiff: return ext == "aif" || ext == "aiff"
        default: return ext == rawValue
        }
    }

    /// What the conversion ring offers for a family, in ring order.
    static func targets(for family: FileFamily) -> [ConvertTarget] {
        switch family {
        case .image: return [.png, .jpg, .heic, .webp, .avif, .tiff, .bmp, .pdf, .txt]
        case .pdf: return [.jpg, .png, .tiff, .txt, .docx, .rtf, .html]
        case .document: return [.pdf, .docx, .rtf, .txt, .html, .odt]
        case .video: return [.mp4, .mov, .m4a, .gif]
        case .audio: return [.m4a, .wav, .aiff]
        case .other: return []
        }
    }

    /// The targets for these files: available on this Mac, and not just the format they already are.
    static func targets(for urls: [URL]) -> [ConvertTarget] {
        targets(for: FileFamily.of(urls)).filter { target in
            target.isAvailable && !urls.allSatisfy { target.isSameFormat(as: $0) }
        }
    }
}

/// The second ring: things to do to a file other than changing its format.
enum FileAction: String, CaseIterable, Identifiable {
    case merge, copyText, compress, metadata, crop, background, redact, annotate, edit

    var id: String { rawValue }

    var label: String {
        switch self {
        case .merge: return "Merge"
        case .copyText: return "Copy Text"
        case .compress: return "Compress"
        case .metadata: return "Metadata"
        case .crop: return "Crop"
        case .background: return "Add BG"
        case .redact: return "Redact"
        case .annotate: return "Annotate"
        case .edit: return "Edit"
        }
    }

    var symbol: String {
        switch self {
        case .merge: return "square.stack"
        case .copyText: return "text.viewfinder"
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .metadata: return "tag.slash"
        case .crop: return "crop"
        case .background: return "photo.on.rectangle"
        case .redact: return "eye.slash"
        case .annotate: return "pencil.tip"
        case .edit: return "slider.horizontal.3"
        }
    }

    /// Opens an editor window instead of running straight away.
    var opensEditor: Bool {
        switch self {
        case .crop, .background, .redact, .annotate, .edit: return true
        case .merge, .copyText, .compress, .metadata: return false
        }
    }

    static func actions(for family: FileFamily) -> [FileAction] {
        switch family {
        case .image, .pdf: return [.copyText, .compress, .metadata, .edit, .annotate, .background, .crop, .redact]
        case .video: return [.compress, .metadata]
        case .audio: return [.compress]
        case .document, .other: return []
        }
    }

    /// Editors work on one image at a time, so they are only offered for a single file. Merge is offered
    /// for two or more PDFs and images, mixed or not.
    static func actions(for urls: [URL]) -> [FileAction] {
        var list = actions(for: FileFamily.of(urls)).filter { !$0.opensEditor || urls.count == 1 }
        if canMerge(urls) {
            list.removeAll { $0 == .merge }
            list.insert(.merge, at: 0)
            // A mix of PDFs and images is "other", which has no actions of its own; reading text still works.
            if !list.contains(.copyText) { list.insert(.copyText, at: 1) }
        }
        return list
    }

    /// Two or more files, each a PDF or an image.
    static func canMerge(_ urls: [URL]) -> Bool {
        urls.count >= 2 && urls.allSatisfy { url in
            let family = FileFamily.of(url)
            return family == .pdf || family == .image
        }
    }
}

enum ConvertOutput {
    /// A free file name next to `source`: "Name.ext", or "Name Suffix.ext", then "… 2", "… 3".
    static func url(nextTo source: URL, suffix: String = "", fileExtension: String,
                    exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL {
        let directory = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + (suffix.isEmpty ? "" : " " + suffix)
        var candidate = directory.appendingPathComponent(base).appendingPathExtension(fileExtension)
        var number = 2
        while exists(candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(number)").appendingPathExtension(fileExtension)
            number += 1
        }
        return candidate
    }

    /// A free folder name next to `source`: "Name Suffix", then "Name Suffix 2", …
    static func folder(nextTo source: URL, suffix: String,
                       exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL {
        let directory = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + " " + suffix
        var candidate = directory.appendingPathComponent(base, isDirectory: true)
        var number = 2
        while exists(candidate.path) {
            candidate = directory.appendingPathComponent("\(base) \(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }

    /// "1.2 MB" for the middle of the ring.
    static func sizeText(for urls: [URL]) -> String {
        let total = urls.reduce(Int64(0)) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}

enum ConvertError: LocalizedError {
    case unreadable, unsupported, failed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable: return "The file couldn't be read."
        case .unsupported: return "That conversion isn't supported for this file."
        case .failed(let reason): return reason
        }
    }
}
