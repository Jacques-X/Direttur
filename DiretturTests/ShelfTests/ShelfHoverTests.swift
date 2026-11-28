import XCTest
@testable import Direttur

final class ShelfHoverTests: XCTestCase {

    private let zones = ShelfHoverZones(rects: [
        CGRect(x: 100, y: 0, width: 200, height: 30),
        CGRect(x: 1100, y: 0, width: 200, height: 30),
    ])

    func testPointsInsideEachRectGiveItsIndex() {
        XCTAssertEqual(zones.zone(containing: CGPoint(x: 150, y: 10)), 0)
        XCTAssertEqual(zones.zone(containing: CGPoint(x: 1200, y: 10)), 1)
    }

    func testPointsInNoRectAreOutside() {
        XCTAssertEqual(zones.zone(containing: CGPoint(x: 50, y: 10)), ShelfHoverZones.outside)
        XCTAssertEqual(zones.zone(containing: CGPoint(x: 150, y: 200)), ShelfHoverZones.outside)
    }

    func testEdgesCountAsInside() {
        XCTAssertEqual(zones.zone(containing: CGPoint(x: 100, y: 0)), 0)
        XCTAssertEqual(zones.zone(containing: CGPoint(x: 300, y: 30)), 0)
    }

    func testFirstMoveAlwaysReports() {
        XCTAssertEqual(zones.transition(from: nil, at: CGPoint(x: 600, y: 500)), ShelfHoverZones.outside)
        XCTAssertEqual(zones.transition(from: nil, at: CGPoint(x: 150, y: 10)), 0)
    }

    func testStayingInTheSameZoneReportsNothing() {
        XCTAssertNil(zones.transition(from: 0, at: CGPoint(x: 160, y: 12)))
        XCTAssertNil(zones.transition(from: ShelfHoverZones.outside, at: CGPoint(x: 600, y: 500)))
    }

    func testEnteringLeavingAndMovingBetweenZonesReport() {
        XCTAssertEqual(zones.transition(from: ShelfHoverZones.outside, at: CGPoint(x: 150, y: 10)), 0)
        XCTAssertEqual(zones.transition(from: 0, at: CGPoint(x: 600, y: 500)), ShelfHoverZones.outside)
        XCTAssertEqual(zones.transition(from: 0, at: CGPoint(x: 1200, y: 10)), 1)
    }

    func testNoRectsReportsOnlyTheFirstMove() {
        let anywhere = ShelfHoverZones(rects: [])
        XCTAssertEqual(anywhere.transition(from: nil, at: CGPoint(x: 5, y: 5)), ShelfHoverZones.outside)
        XCTAssertNil(anywhere.transition(from: ShelfHoverZones.outside, at: CGPoint(x: 900, y: 700)))
    }
}
