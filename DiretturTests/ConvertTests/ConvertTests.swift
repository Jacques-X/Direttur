import XCTest
@testable import Direttur

final class ConvertTests: XCTestCase {

    private let folder = URL(fileURLWithPath: "/tmp/convert-tests")

    func testFamiliesFromExtensions() {
        XCTAssertEqual(FileFamily.of(folder.appendingPathComponent("a.PNG")), .image)
        XCTAssertEqual(FileFamily.of(folder.appendingPathComponent("a.pdf")), .pdf)
        XCTAssertEqual(FileFamily.of(folder.appendingPathComponent("a.docx")), .document)
        XCTAssertEqual(FileFamily.of(folder.appendingPathComponent("a.mov")), .video)
        XCTAssertEqual(FileFamily.of(folder.appendingPathComponent("a.wav")), .audio)
        XCTAssertEqual(FileFamily.of([folder.appendingPathComponent("a.png"), folder.appendingPathComponent("b.pdf")]), .other)
    }

    func testTheRingNeverOffersTheFormatAFileAlreadyIs() {
        let jpeg = [folder.appendingPathComponent("photo.jpeg")]
        XCTAssertFalse(ConvertTarget.targets(for: jpeg).contains(.jpg))
        XCTAssertTrue(ConvertTarget.targets(for: jpeg).contains(.png))
        XCTAssertTrue(ConvertTarget.targets(for: [folder.appendingPathComponent("doc.pdf")]).contains(.docx))
        XCTAssertTrue(ConvertTarget.targets(for: [folder.appendingPathComponent("x.zip")]).isEmpty)
    }

    func testEditorsAreOnlyOfferedForOneFile() {
        let one = [folder.appendingPathComponent("a.png")]
        let two = one + [folder.appendingPathComponent("b.png")]
        XCTAssertTrue(FileAction.actions(for: one).contains(.crop))
        XCTAssertFalse(FileAction.actions(for: two).contains(.crop))
        XCTAssertTrue(FileAction.actions(for: two).contains(.compress))
    }

    func testOutputNamesDontOverwrite() {
        let source = folder.appendingPathComponent("Page 001.pdf")
        let taken: Set<String> = [folder.appendingPathComponent("Page 001.jpg").path,
                                  folder.appendingPathComponent("Page 001 2.jpg").path]
        XCTAssertEqual(ConvertOutput.url(nextTo: source, fileExtension: "jpg", exists: { taken.contains($0) }).lastPathComponent,
                       "Page 001 3.jpg")
        XCTAssertEqual(ConvertOutput.url(nextTo: source, suffix: "Cropped", fileExtension: "png", exists: { _ in false }).lastPathComponent,
                       "Page 001 Cropped.png")
    }

    func testRingHitTesting() {
        let center = CGPoint(x: 100, y: 100)
        // Four slices: 0 at the top, then clockwise (y grows downwards).
        XCTAssertEqual(RingGeometry.index(at: CGPoint(x: 110, y: 20), center: center, count: 4), 0)
        XCTAssertEqual(RingGeometry.index(at: CGPoint(x: 180, y: 110), center: center, count: 4), 1)
        XCTAssertEqual(RingGeometry.index(at: CGPoint(x: 90, y: 180), center: center, count: 4), 2)
        XCTAssertEqual(RingGeometry.index(at: CGPoint(x: 20, y: 90), center: center, count: 4), 3)
        XCTAssertNil(RingGeometry.index(at: center, center: center, count: 4), "The middle does nothing")
        XCTAssertNil(RingGeometry.index(at: CGPoint(x: 100, y: -200), center: center, count: 4), "Far outside")
    }

    private func solidImage(width: Int, height: Int) -> CGImage {
        let context = EditorRendering.context(width: width, height: height)!
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    func testCropUsesTopLeftNormalisedRects() {
        let image = solidImage(width: 400, height: 200)
        let cropped = EditorRendering.crop(image, to: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(cropped?.width, 200)
        XCTAssertEqual(cropped?.height, 100)
    }

    func testBackgroundAddsPaddingAndHonoursTheRatio() {
        let image = solidImage(width: 400, height: 200)
        var settings = EditorRendering.BackgroundSettings()
        settings.padding = 0.1
        let padded = EditorRendering.background(image, settings)
        XCTAssertEqual(padded?.width, 480)
        XCTAssertEqual(padded?.height, 280)
        settings.ratio = .square
        let square = EditorRendering.background(image, settings)
        XCTAssertEqual(square?.width, square?.height)
    }

    func testAdjustRotatesAQuarterTurn() {
        let image = solidImage(width: 300, height: 100)
        var settings = EditorRendering.Adjustments()
        settings.quarterTurns = 1
        let turned = EditorRendering.adjust(image, settings)
        XCTAssertEqual(turned?.width, 100)
        XCTAssertEqual(turned?.height, 300)
    }

    func testEditedImagesKeepTheirFormatButBackgroundsArePNG() {
        let jpeg = folder.appendingPathComponent("a.jpg")
        XCTAssertEqual(ImageEditorModel.outputFormat(for: jpeg, tool: .crop), .jpg)
        XCTAssertEqual(ImageEditorModel.outputFormat(for: jpeg, tool: .background), .png)
        XCTAssertEqual(ImageEditorModel.outputFormat(for: folder.appendingPathComponent("a.pdf"), tool: .crop), .png)
    }

    func testRealConversionRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appendingPathComponent("square.png")
        try FileConverter.encode(solidImage(width: 64, height: 64), to: png, type: .png)

        let jpeg = try FileConverter.writeImage(FileConverter.loadImage(png), from: png, as: .jpg)
        XCTAssertEqual(jpeg.lastPathComponent, "square.jpg")
        XCTAssertEqual(try FileConverter.loadImage(jpeg).width, 64)

        let pdf = try FileConverter.writeImage(FileConverter.loadImage(png), from: png, as: .pdf)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.path))
    }

    func testRTFConvertsToTextAndDocxOffTheMainThread() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("note.rtf")
        let original = NSAttributedString(string: "Hello from a background thread")
        let rtf = try original.data(from: NSRange(location: 0, length: original.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        try rtf.write(to: source)

        let outputs = try await Task.detached(priority: .userInitiated) { () async throws -> [URL] in
            XCTAssertFalse(Thread.isMainThread)
            let text = try await FileConverter.convert(source, to: .txt)
            let docx = try await FileConverter.convert(source, to: .docx)
            return text + docx
        }.value

        XCTAssertEqual(outputs.map(\.lastPathComponent), ["note.txt", "note.docx"])
        XCTAssertTrue(try String(contentsOf: outputs[0], encoding: .utf8).contains("Hello from a background thread"))
        XCTAssertGreaterThan(try Data(contentsOf: outputs[1]).count, 0)
    }

    func testOnlyWebKitAndViewBackedStepsStayOnTheMainThread() {
        XCTAssertTrue(FileConverter.readsOnMainThread(folder.appendingPathComponent("a.HTML")))
        XCTAssertFalse(FileConverter.readsOnMainThread(folder.appendingPathComponent("a.docx")))
        XCTAssertTrue(FileConverter.writesOnMainThread(.pdf))
        XCTAssertFalse(FileConverter.writesOnMainThread(.docx))
        XCTAssertFalse(FileConverter.writesOnMainThread(.txt))
    }
}
