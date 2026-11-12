import AppKit
import CoreImage
import XCTest
@testable import Conductor

final class TextGrabberTests: XCTestCase {

    func testLinesCanBeKeptOrJoined() {
        let lines = ["The quick brown", "fox jumps over the la-", "zy dog."]
        XCTAssertEqual(TextGrabber.joined(lines, keepLineBreaks: true), "The quick brown\nfox jumps over the la-\nzy dog.")
        XCTAssertEqual(TextGrabber.joined(lines, keepLineBreaks: false), "The quick brown fox jumps over the lazy dog.")
    }

    private func render(_ text: String) throws -> CGImage {
        let image = NSImage(size: NSSize(width: 900, height: 200), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            (text as NSString).draw(at: CGPoint(x: 30, y: 60), withAttributes: [
                .font: NSFont.systemFont(ofSize: 64, weight: .medium),
                .foregroundColor: NSColor.black,
            ])
            return true
        }
        return try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    func testReadsTextInAnImage() throws {
        let found = try TextGrabber.read(try render("Conductor 2026"))
        guard case .text(let text)? = found else { return XCTFail("No text found") }
        XCTAssertTrue(text.contains("Conductor"), text)
    }

    func testAQRCodeWinsOverText() throws {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("https://example.com/hello".utf8), forKey: "inputMessage")
        let output = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let image = try XCTUnwrap(CIContext().createCGImage(output, from: output.extent))
        XCTAssertEqual(try TextGrabber.read(image), .code("https://example.com/hello"))
    }

    func testABlankImageHasNothing() throws {
        XCTAssertNil(try TextGrabber.read(try render("")))
    }
}
