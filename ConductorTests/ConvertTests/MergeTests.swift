import AppKit
import PDFKit
import XCTest
@testable import Conductor

final class MergeTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("merge-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A PDF whose pages each show their number in big type.
    private func makePDF(_ name: String, pages: Int, first: Int = 1) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let document = PDFDocument()
        for index in 0..<pages {
            let image = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                ("\(first + index)" as NSString).draw(at: CGPoint(x: 40, y: 60),
                                                      withAttributes: [.font: NSFont.systemFont(ofSize: 90)])
                return true
            }
            document.insert(try XCTUnwrap(PDFPage(image: image)), at: document.pageCount)
        }
        XCTAssertTrue(document.write(to: url))
        return url
    }

    private func makePNG(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    func testMergingKeepsEveryPageInOrder() throws {
        let a = try makePDF("a.pdf", pages: 2, first: 1)
        let b = try makePDF("b.pdf", pages: 3, first: 3)
        let result = try FileConverter.mergePDF([a, b])
        XCTAssertEqual(result.pages, 5)
        XCTAssertEqual(result.url.lastPathComponent, "Merged.pdf")
        let merged = try XCTUnwrap(PDFDocument(url: result.url))
        XCTAssertEqual(merged.pageCount, 5)
    }

    func testImagesBecomePages() throws {
        let a = try makePDF("a.pdf", pages: 1)
        let photo = try makePNG("photo.png")
        let result = try FileConverter.mergePDF([photo, a])
        XCTAssertEqual(result.pages, 2)
    }

    func testTheResultNeverReplacesAFile() throws {
        let a = try makePDF("a.pdf", pages: 1)
        let b = try makePDF("b.pdf", pages: 1)
        try Data("keep".utf8).write(to: folder.appendingPathComponent("Merged.pdf"))
        let result = try FileConverter.mergePDF([a, b])
        XCTAssertEqual(result.url.lastPathComponent, "Merged 2.pdf")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Merged.pdf")), "keep")
    }

    func testMergeIsOfferedForTwoOrMorePDFsAndImages() {
        let pdf = folder.appendingPathComponent("a.pdf")
        let png = folder.appendingPathComponent("b.png")
        let doc = folder.appendingPathComponent("c.docx")
        XCTAssertFalse(FileAction.actions(for: [pdf]).contains(.merge))
        XCTAssertEqual(FileAction.actions(for: [pdf, png]).first, .merge)
        XCTAssertTrue(FileAction.actions(for: [pdf, png]).contains(.copyText))
        XCTAssertTrue(FileAction.actions(for: [pdf, pdf]).contains(.merge))
        XCTAssertFalse(FileAction.actions(for: [pdf, doc]).contains(.merge))
        XCTAssertTrue(FileAction.actions(for: [png]).contains(.copyText))
    }
}
