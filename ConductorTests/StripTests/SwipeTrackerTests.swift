import XCTest
@testable import Conductor

final class SwipeTrackerTests: XCTestCase {

    func testSwipeBeginsOnlyAfterFingerCountIsStable() {
        var t = SwipeTracker(fingerCount: 3)
        XCTAssertEqual(t.feed(fingers: 3, centroidX: 0.5, time: 0.00), [])
        XCTAssertEqual(t.feed(fingers: 3, centroidX: 0.5, time: 0.02), [])
        XCTAssertEqual(t.feed(fingers: 3, centroidX: 0.5, time: 0.06), [.began])
    }

    func testTransientFingerCountDoesNotStartSwipe() {
        var t = SwipeTracker(fingerCount: 3)
        // A 4-finger gesture lands: 2 -> 3 -> 4 fingers quickly.
        XCTAssertEqual(t.feed(fingers: 2, centroidX: 0.5, time: 0.00), [])
        XCTAssertEqual(t.feed(fingers: 3, centroidX: 0.5, time: 0.01), [])
        XCTAssertEqual(t.feed(fingers: 4, centroidX: 0.5, time: 0.02), [])
        XCTAssertEqual(t.feed(fingers: 4, centroidX: 0.6, time: 0.10), [])
        XCTAssertFalse(t.isSwiping)
    }

    func testMovementAfterBeginIsReportedAsDeltas() {
        var t = SwipeTracker(fingerCount: 3)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.00)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.06)   // began, reference = 0.5
        let events = t.feed(fingers: 3, centroidX: 0.55, time: 0.08)
        XCTAssertEqual(events.count, 1)
        if case .moved(let dx) = events[0] {
            XCTAssertEqual(dx, 0.05, accuracy: 0.0001)
        } else {
            XCTFail("Expected a moved event")
        }
    }

    func testReleaseReportsVelocityInFingerDirection() {
        var t = SwipeTracker(fingerCount: 3)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.00)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.06)
        _ = t.feed(fingers: 3, centroidX: 0.55, time: 0.08)
        _ = t.feed(fingers: 3, centroidX: 0.60, time: 0.10)
        let events = t.feed(fingers: 0, centroidX: 0, time: 0.12)
        guard case .ended(let v)? = events.first else { return XCTFail("Expected ended") }
        XCTAssertGreaterThan(v, 0, "Fingers moved right, so velocity should be positive")
        XCTAssertFalse(t.isSwiping)
    }

    func testLeftwardSwipeHasNegativeVelocity() {
        var t = SwipeTracker(fingerCount: 3)
        _ = t.feed(fingers: 3, centroidX: 0.8, time: 0.00)
        _ = t.feed(fingers: 3, centroidX: 0.8, time: 0.06)
        _ = t.feed(fingers: 3, centroidX: 0.7, time: 0.08)
        _ = t.feed(fingers: 3, centroidX: 0.6, time: 0.10)
        guard case .ended(let v)? = t.feed(fingers: 2, centroidX: 0, time: 0.12).first else {
            return XCTFail("Expected ended")
        }
        XCTAssertLessThan(v, 0)
    }

    func testAddingAFingerEndsTheSwipe() {
        var t = SwipeTracker(fingerCount: 3)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.00)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.06)
        let events = t.feed(fingers: 4, centroidX: 0.5, time: 0.08)
        XCTAssertEqual(events.count, 1)
        if case .ended = events[0] {} else { XCTFail("Expected ended") }
    }

    func testStationaryFingersEmitNoMovement() {
        var t = SwipeTracker(fingerCount: 3)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.00)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.06)
        XCTAssertEqual(t.feed(fingers: 3, centroidX: 0.5, time: 0.08), [])
    }

    func testFourFingerConfiguration() {
        var t = SwipeTracker(fingerCount: 4)
        _ = t.feed(fingers: 3, centroidX: 0.5, time: 0.00)
        XCTAssertEqual(t.feed(fingers: 3, centroidX: 0.5, time: 0.2), [])
        _ = t.feed(fingers: 4, centroidX: 0.5, time: 0.3)
        XCTAssertEqual(t.feed(fingers: 4, centroidX: 0.5, time: 0.36), [.began])
    }

    func testMostlyVerticalMovementIsReportedOnceAndStopsHorizontalEvents() {
        var tracker = SwipeTracker(fingerCount: 3)
        _ = tracker.feed(fingers: 3, centroidX: 0.5, centroidY: 0.3, time: 0)
        let began = tracker.feed(fingers: 3, centroidX: 0.5, centroidY: 0.3, time: 0.06)
        XCTAssertEqual(began, [.began])

        let up = tracker.feed(fingers: 3, centroidX: 0.51, centroidY: 0.38, time: 0.08)
        XCTAssertEqual(up, [.vertical(up: true)])

        let more = tracker.feed(fingers: 3, centroidX: 0.55, centroidY: 0.45, time: 0.10)
        XCTAssertEqual(more, [])

        let end = tracker.feed(fingers: 0, centroidX: 0, centroidY: 0, time: 0.12)
        XCTAssertEqual(end, [.ended(velocity: 0)])
    }

    func testSwipeDownIsReportedAsDown() {
        var tracker = SwipeTracker(fingerCount: 3)
        _ = tracker.feed(fingers: 3, centroidX: 0.5, centroidY: 0.6, time: 0)
        _ = tracker.feed(fingers: 3, centroidX: 0.5, centroidY: 0.6, time: 0.06)
        let down = tracker.feed(fingers: 3, centroidX: 0.5, centroidY: 0.5, time: 0.08)
        XCTAssertEqual(down, [.vertical(up: false)])
    }

    func testHorizontalSwipeWithSlightDriftStillScrolls() {
        var tracker = SwipeTracker(fingerCount: 3)
        _ = tracker.feed(fingers: 3, centroidX: 0.3, centroidY: 0.5, time: 0)
        _ = tracker.feed(fingers: 3, centroidX: 0.3, centroidY: 0.5, time: 0.06)
        let events = tracker.feed(fingers: 3, centroidX: 0.4, centroidY: 0.53, time: 0.08)
        XCTAssertEqual(events.count, 1)
        if case .moved(let dx) = events[0] { XCTAssertEqual(dx, 0.1, accuracy: 0.0001) } else { XCTFail("expected a move") }
    }
}
