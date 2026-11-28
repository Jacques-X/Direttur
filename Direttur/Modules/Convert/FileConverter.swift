import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Converts files and runs the quick actions, writing results next to the originals with macOS's own
/// frameworks (ImageIO, PDFKit, the text system, AVFoundation, Vision, afconvert). Nothing is uploaded.
enum FileConverter {

    // MARK: - Conversions

    /// Converts one file and returns what was written (several files for a multi-page PDF to images).
    static func convert(_ url: URL, to target: ConvertTarget) async throws -> [URL] {
        switch FileFamily.of(url) {
        case .image:
            let image = try loadImage(url)
            return [try writeImage(image, from: url, as: target)]
        case .pdf:
            return try await convertPDF(url, to: target)
        case .document:
            return try await convertDocument(url, to: target)
        case .video:
            return [try await convertVideo(url, to: target)]
        case .audio:
            return [try convertAudio(url, to: target, bitRate: 256_000, suffix: "")]
        case .other:
            throw ConvertError.unsupported
        }
    }

    // MARK: Images

    /// Loads the first image in a file the right way up (EXIF orientation applied).
    static func loadImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ConvertError.unreadable }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height, 1),
        ]
        if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) { return image }
        if let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
        throw ConvertError.unreadable
    }

    /// Writes `image` next to `source` in the target format.
    static func writeImage(_ image: CGImage, from source: URL, as target: ConvertTarget,
                           suffix: String = "", quality: Double = 0.9) throws -> URL {
        let out = ConvertOutput.url(nextTo: source, suffix: suffix, fileExtension: target.fileExtension)
        switch target {
        case .pdf:
            try writePDF(image, to: out)
        case .txt:
            try recognizeText(in: image).write(to: out, atomically: true, encoding: .utf8)
        default:
            guard let type = target.imageType else { throw ConvertError.unsupported }
            try encode(image, to: out, type: type, quality: quality)
        }
        return out
    }

    /// Encodes with ImageIO. Formats without transparency get a white background instead of black.
    static func encode(_ image: CGImage, to url: URL, type: UTType, quality: Double = 0.9,
                       properties: [CFString: Any] = [:]) throws {
        let opaque = type == .jpeg || type == .bmp
        let picture = opaque ? (flattened(image) ?? image) : image
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConvertError.unsupported
        }
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, picture, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed("The image couldn't be saved.") }
    }

    /// The image drawn over white (for JPEG and BMP, which have no transparency).
    static func flattened(_ image: CGImage) -> CGImage? {
        guard image.alphaInfo != .none, image.alphaInfo != .noneSkipFirst, image.alphaInfo != .noneSkipLast,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    static func writePDF(_ image: CGImage, to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else {
            throw ConvertError.failed("The PDF couldn't be created.")
        }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
    }

    /// Reads the text in an image (on this Mac, with Vision).
    static func recognizeText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        guard !lines.isEmpty else { throw ConvertError.failed("No text was found in the image.") }
        return lines.joined(separator: "\n")
    }

    // MARK: PDFs

    /// Joins PDFs and images, in this order, into one PDF saved as "Merged.pdf" next to the first file
    /// (never over an existing file). Each image becomes a page no larger than A4.
    static func mergePDF(_ urls: [URL], to output: URL? = nil) throws -> (url: URL, pages: Int) {
        guard let first = urls.first else { throw ConvertError.unsupported }
        let merged = PDFDocument()
        for url in urls {
            switch FileFamily.of(url) {
            case .pdf:
                guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable }
                if document.isLocked { throw ConvertError.failed("\(url.lastPathComponent) is password-protected.") }
                for index in 0..<document.pageCount {
                    // Pages belong to their document; inserting one into another needs a copy.
                    guard let page = document.page(at: index)?.copy() as? PDFPage else { continue }
                    merged.insert(page, at: merged.pageCount)
                }
            case .image:
                let image = try loadImage(url)
                let width = CGFloat(image.width), height = CGFloat(image.height)
                let scale = min(1, 842 / max(width, height, 1))
                let picture = NSImage(cgImage: image, size: NSSize(width: width * scale, height: height * scale))
                guard let page = PDFPage(image: picture) else { throw ConvertError.unreadable }
                merged.insert(page, at: merged.pageCount)
            default:
                throw ConvertError.failed("\(url.lastPathComponent) is not a PDF or an image.")
            }
        }
        guard merged.pageCount > 0 else { throw ConvertError.failed("There were no pages to merge.") }
        let destination = output ?? ConvertOutput.url(
            nextTo: first.deletingLastPathComponent().appendingPathComponent("Merged"), fileExtension: "pdf")
        guard merged.write(to: destination) else { throw ConvertError.failed("The merged PDF couldn't be saved.") }
        return (destination, merged.pageCount)
    }

    static func convertPDF(_ url: URL, to target: ConvertTarget) async throws -> [URL] {
        guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable }
        switch target {
        case .jpg, .png, .tiff:
            let count = min(document.pageCount, 200)
            guard count > 0 else { throw ConvertError.unreadable }
            if count == 1, let page = document.page(at: 0), let image = render(page) {
                return [try writeImage(image, from: url, as: target)]
            }
            // Several pages: one image per page, in a folder next to the PDF.
            let folder = ConvertOutput.folder(nextTo: url, suffix: "(\(target.label))")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = url.deletingPathExtension().lastPathComponent
            var written: [URL] = []
            for index in 0..<count {
                guard let page = document.page(at: index), let image = render(page), let type = target.imageType else { continue }
                let out = folder.appendingPathComponent("\(name) - Page \(index + 1)").appendingPathExtension(target.fileExtension)
                try encode(image, to: out, type: type)
                written.append(out)
            }
            return written
        case .txt:
            guard let text = document.string, !text.isEmpty else { throw ConvertError.failed("This PDF has no text (it may be scanned).") }
            let out = ConvertOutput.url(nextTo: url, fileExtension: "txt")
            try text.write(to: out, atomically: true, encoding: .utf8)
            return [out]
        case .docx, .rtf, .html:
            let text = NSMutableAttributedString()
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index), let pageText = page.attributedString else { continue }
                if text.length > 0 { text.append(NSAttributedString(string: "\n\n")) }
                text.append(pageText)
            }
            guard text.length > 0 else { throw ConvertError.failed("This PDF has no text (it may be scanned).") }
            let out = try await writeDocument(NSAttributedString(attributedString: text), nextTo: url, as: target)
            return [out]
        default:
            throw ConvertError.unsupported
        }
    }

    /// A page as an image at twice its size (about 144 dpi), on white.
    static func render(_ page: PDFPage, scale: CGFloat = 2) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    /// The image an editor works on: the image itself, or a PDF's first page.
    static func editableImage(for url: URL) throws -> CGImage {
        if FileFamily.of(url) == .pdf {
            guard let page = PDFDocument(url: url)?.page(at: 0), let image = render(page) else { throw ConvertError.unreadable }
            return image
        }
        return try loadImage(url)
    }

    // MARK: Documents
    //
    // Which text-system calls need the main thread:
    //  - Reading HTML/web archives (`NSAttributedString(url:)` uses WebKit): main.
    //  - Reading RTF/RTFD/DOC/DOCX/ODT/plain, and `data(from:documentAttributes:)` for txt/rtf/docx/odt: any thread.
    //  - Writing HTML is kept on main to be safe (cheap, and the HTML writer is the one the docs warn about).
    //  - PDF output goes through `NSPrintOperation` + `NSTextView` (a view): main.

    /// Input types whose reader uses WebKit and so must run on the main thread.
    static func readsOnMainThread(_ url: URL) -> Bool {
        ["html", "htm", "xhtml", "shtml", "webarchive"].contains(url.pathExtension.lowercased())
    }

    /// Output types whose writer needs the main thread (a text view or the HTML writer).
    static func writesOnMainThread(_ target: ConvertTarget) -> Bool {
        target == .pdf || target == .html
    }

    /// Converts a text document. Everything that can runs off the main thread; the HTML reader and the
    /// PDF/HTML writers hop to it for their step only.
    static func convertDocument(_ url: URL, to target: ConvertTarget) async throws -> [URL] {
        if readsOnMainThread(url) {
            let text = try await MainActor.run { MainThreadText(try readDocument(url)) }
            return [try await writeDocument(text.value, nextTo: url, as: target)]
        }
        let text = try readDocument(url)
        return [try await writeDocument(text, nextTo: url, as: target)]
    }

    /// Reads a document (plain text and Markdown as text). Not for HTML: see `readsOnMainThread`.
    static func readDocument(_ url: URL) throws -> NSAttributedString {
        if ["md", "markdown", "txt", "text"].contains(url.pathExtension.lowercased()) {
            return NSAttributedString(string: try String(contentsOf: url, encoding: .utf8))
        }
        return try NSAttributedString(url: url, options: [:], documentAttributes: nil)
    }

    /// Writes `text` next to `source` in the target format, hopping to the main thread only if it must.
    static func writeDocument(_ text: NSAttributedString, nextTo source: URL, as target: ConvertTarget) async throws -> URL {
        let out = ConvertOutput.url(nextTo: source, fileExtension: target.fileExtension)
        if writesOnMainThread(target) {
            let box = MainThreadText(text)
            try await MainActor.run { try writeMainThreadFormat(box.value, to: out, as: target) }
        } else {
            try writeData(text, to: out, as: target)
        }
        return out
    }

    /// The formats that are safe off the main thread.
    static func writeData(_ text: NSAttributedString, to out: URL, as target: ConvertTarget) throws {
        let range = NSRange(location: 0, length: text.length)
        let type: NSAttributedString.DocumentType
        switch target {
        case .txt:
            try text.string.write(to: out, atomically: true, encoding: .utf8)
            return
        case .rtf: type = .rtf
        case .docx: type = .officeOpenXML
        case .odt: type = .openDocument
        case .html: type = .html
        default: throw ConvertError.unsupported
        }
        try text.data(from: range, documentAttributes: [.documentType: type]).write(to: out)
    }

    @MainActor
    private static func writeMainThreadFormat(_ text: NSAttributedString, to out: URL, as target: ConvertTarget) throws {
        if target == .pdf {
            try printPDF(text, to: out)
        } else {
            try writeData(text, to: out, as: target)
        }
    }

    /// Carries an `NSAttributedString` between threads. The string is never touched by two threads at once:
    /// it is handed over whole, and not used by the sender afterwards.
    private struct MainThreadText: @unchecked Sendable {
        let value: NSAttributedString
        init(_ value: NSAttributedString) { self.value = value }
    }

    /// Lays the text out on Letter/A4 pages (whichever this Mac's region uses) and saves it as a PDF.
    @MainActor
    static func printPDF(_ text: NSAttributedString, to url: URL) throws {
        let info = NSPrintInfo(dictionary: [.jobSavingURL: url])
        info.jobDisposition = .save
        info.paperSize = NSPrintInfo.shared.paperSize
        info.topMargin = 54; info.bottomMargin = 54; info.leftMargin = 54; info.rightMargin = 54
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false

        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.textStorage?.setAttributedString(text)
        if let container = view.textContainer, let layout = view.layoutManager {
            layout.ensureLayout(for: container)
            view.frame.size.height = max(100, layout.usedRect(for: container).height)
        }
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run() else { throw ConvertError.failed("The PDF couldn't be created.") }
    }

    // MARK: Video

    static func convertVideo(_ url: URL, to target: ConvertTarget) async throws -> URL {
        switch target {
        case .mp4: return try await export(url, preset: AVAssetExportPresetHighestQuality, type: .mp4, ext: "mp4")
        case .mov: return try await export(url, preset: AVAssetExportPresetHighestQuality, type: .mov, ext: "mov")
        case .m4a: return try await export(url, preset: AVAssetExportPresetAppleM4A, type: .m4a, ext: "m4a")
        case .gif: return try await makeGIF(from: url)
        default: throw ConvertError.unsupported
        }
    }

    static func export(_ url: URL, preset: String, type: AVFileType, ext: String, suffix: String = "",
                       stripMetadata: Bool = false) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw ConvertError.unsupported }
        let out = ConvertOutput.url(nextTo: url, suffix: suffix, fileExtension: ext)
        session.outputURL = out
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        if stripMetadata {
            session.metadata = []
            session.metadataItemFilter = .forSharing()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        guard session.status == .completed else {
            throw ConvertError.failed(session.error?.localizedDescription ?? "The export didn't finish.")
        }
        return out
    }

    /// The first 15 seconds as an animated GIF: 10 frames a second, at most 480 points wide.
    static func makeGIF(from url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let length = min(max(duration, 0.1), 15)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)

        let fps = 10.0
        let frameCount = max(1, Int(length * fps))
        let out = ConvertOutput.url(nextTo: url, fileExtension: "gif")
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, frameCount, nil) else {
            throw ConvertError.unsupported
        }
        let fileProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        CGImageDestinationSetProperties(destination, fileProperties)
        let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        for index in 0..<frameCount {
            let time = CMTime(seconds: Double(index) / fps, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image else { continue }
            CGImageDestinationAddImage(destination, image, frameProperties)
        }
        guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed("The GIF couldn't be saved.") }
        return out
    }

    // MARK: Audio (afconvert ships with macOS)

    static func convertAudio(_ url: URL, to target: ConvertTarget, bitRate: Int, suffix: String) throws -> URL {
        let arguments: [String]
        switch target {
        case .m4a: arguments = ["-f", "m4af", "-d", "aac", "-b", String(bitRate)]
        case .wav: arguments = ["-f", "WAVE", "-d", "LEI16"]
        case .aiff: arguments = ["-f", "AIFF", "-d", "BEI16"]
        default: throw ConvertError.unsupported
        }
        let out = ConvertOutput.url(nextTo: url, suffix: suffix, fileExtension: target.fileExtension)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = arguments + [url.path, out.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ConvertError.failed("The audio couldn't be converted.") }
        return out
    }

    // MARK: - Quick actions

    /// Compress: smaller images (lossy, at most 3840 px), PDFs with their images recompressed,
    /// medium-quality video, 128 kbit/s AAC audio.
    static func compress(_ url: URL) async throws -> URL {
        switch FileFamily.of(url) {
        case .image:
            var image = try loadImage(url)
            image = scaledDown(image, maxSide: 3840) ?? image
            // Lossy formats stay what they are; everything else becomes JPEG.
            let target: ConvertTarget
            switch url.pathExtension.lowercased() {
            case "heic": target = .heic
            case "webp" where ConvertTarget.webp.isAvailable: target = .webp
            default: target = .jpg
            }
            return try writeImage(image, from: url, as: target, suffix: "Compressed", quality: 0.6)
        case .pdf:
            guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable }
            let out = ConvertOutput.url(nextTo: url, suffix: "Compressed", fileExtension: "pdf")
            // Recompressing the images needs macOS 13.4; earlier versions just save it again.
            var options: [PDFDocumentWriteOption: Any] = [:]
            if #available(macOS 13.4, *) {
                options[.saveImagesAsJPEGOption] = true
                options[.optimizeImagesForScreenOption] = true
            }
            guard document.write(to: out, withOptions: options) else { throw ConvertError.failed("The PDF couldn't be saved.") }
            return out
        case .video:
            return try await export(url, preset: AVAssetExportPresetMediumQuality, type: .mp4, ext: "mp4", suffix: "Compressed")
        case .audio:
            return try convertAudio(url, to: .m4a, bitRate: 128_000, suffix: "Compressed")
        case .document, .other:
            throw ConvertError.unsupported
        }
    }

    /// Removes camera, location and other metadata, keeping the picture the right way up.
    static func stripMetadata(_ url: URL) async throws -> URL {
        switch FileFamily.of(url) {
        case .image:
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source) else {
                throw ConvertError.unreadable
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            let out = ConvertOutput.url(nextTo: url, suffix: "No Metadata", fileExtension: url.pathExtension)
            guard let destination = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { throw ConvertError.unsupported }
            var options: [CFString: Any] = [
                kCGImagePropertyExifDictionary: kCFNull as Any,
                kCGImagePropertyGPSDictionary: kCFNull as Any,
                kCGImagePropertyIPTCDictionary: kCFNull as Any,
                kCGImagePropertyTIFFDictionary: kCFNull as Any,
                kCGImagePropertyMakerAppleDictionary: kCFNull as Any,
            ]
            if let orientation = properties[kCGImagePropertyOrientation] { options[kCGImagePropertyOrientation] = orientation }
            CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ConvertError.failed("The image couldn't be saved.") }
            return out
        case .pdf:
            guard let document = PDFDocument(url: url) else { throw ConvertError.unreadable }
            document.documentAttributes = [:]
            let out = ConvertOutput.url(nextTo: url, suffix: "No Metadata", fileExtension: "pdf")
            guard document.write(to: out) else { throw ConvertError.failed("The PDF couldn't be saved.") }
            return out
        case .video:
            let ext = url.pathExtension.lowercased()
            let type: AVFileType = ext == "mov" ? .mov : .mp4
            return try await export(url, preset: AVAssetExportPresetPassthrough, type: type,
                                    ext: ext == "mov" ? "mov" : "mp4", suffix: "No Metadata", stripMetadata: true)
        case .audio, .document, .other:
            throw ConvertError.unsupported
        }
    }

    static func scaledDown(_ image: CGImage, maxSide: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxSide else { return nil }
        let scale = CGFloat(maxSide) / CGFloat(longest)
        let width = Int(CGFloat(image.width) * scale), height = Int(CGFloat(image.height) * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
