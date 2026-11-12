import XCTest
@testable import Conductor

final class DragSessionDetectorTests: XCTestCase {

    func testADragThatChangesThePasteboardWithContentIsRecognised() {
        var detector = DragSessionDetector()
        detector.mouseDown(changeCount: 10)
        XCTAssertFalse(detector.mouseDragged(changeCount: 10, hasDroppableContent: true))
        XCTAssertTrue(detector.mouseDragged(changeCount: 11, hasDroppableContent: true))
        XCTAssertTrue(detector.isActive)
    }

    func testItIsReportedOnlyOnce() {
        var detector = DragSessionDetector()
        detector.mouseDown(changeCount: 1)
        XCTAssertTrue(detector.mouseDragged(changeCount: 2, hasDroppableContent: true))
        XCTAssertFalse(detector.mouseDragged(changeCount: 3, hasDroppableContent: true))
        XCTAssertTrue(detector.isActive)
    }

    func testWindowDragsAndTextSelectionDoNotCount() {
        var detector = DragSessionDetector()
        detector.mouseDown(changeCount: 5)
        XCTAssertFalse(detector.mouseDragged(changeCount: 5, hasDroppableContent: true))
        XCTAssertFalse(detector.isActive)
    }

    func testAPasteboardChangeWithNothingDroppableDoesNotCount() {
        var detector = DragSessionDetector()
        detector.mouseDown(changeCount: 5)
        XCTAssertFalse(detector.mouseDragged(changeCount: 6, hasDroppableContent: false))
    }

    func testMouseUpEndsTheSessionAndReportsIt() {
        var detector = DragSessionDetector()
        detector.mouseDown(changeCount: 1)
        _ = detector.mouseDragged(changeCount: 2, hasDroppableContent: true)
        XCTAssertTrue(detector.mouseUp())
        XCTAssertFalse(detector.isActive)
        XCTAssertFalse(detector.mouseUp())
    }

    func testDraggingWithoutAMouseDownIsIgnored() {
        var detector = DragSessionDetector()
        XCTAssertFalse(detector.mouseDragged(changeCount: 2, hasDroppableContent: true))
    }
}
