import XCTest
@testable import Conductor

final class OverviewLayoutTests: XCTestCase {

    private let size = CGSize(width: 1000, height: 800)

    func testSelectedSlotIsAtTheTopAndLarger() {
        let slot = OverviewLayout.slot(index: 0, count: 4, rotation: 0, in: size)
        XCTAssertEqual(slot.center.x, 500, accuracy: 0.001)
        XCTAssertEqual(slot.center.y, 136, accuracy: 0.001)   // 400 - 0.33 * 800
        XCTAssertEqual(slot.scale, 1.15, accuracy: 0.001)
        XCTAssertEqual(slot.alpha, 1, accuracy: 0.001)
    }

    func testOppositeSlotIsAtTheBottomAndNormalSize() {
        let opposite = OverviewLayout.slot(index: 2, count: 4, rotation: 0, in: size)
        XCTAssertEqual(opposite.center.x, 500, accuracy: 0.001)
        XCTAssertEqual(opposite.center.y, 664, accuracy: 0.001)
        XCTAssertEqual(opposite.scale, 1, accuracy: 0.001)
    }

    func testAllSlotsLieOnTheSameCircle() {
        let r = OverviewLayout.radius(in: size)
        for index in 0..<5 {
            let c = OverviewLayout.slot(index: index, count: 5, rotation: 0.3, in: size).center
            XCTAssertEqual(hypot(c.x - 500, c.y - 400), r, accuracy: 0.001)
        }
    }

    func testRotationBringsNextItemToTheFront() {
        let slot = OverviewLayout.slot(index: 1, count: 4, rotation: 1, in: size)
        XCTAssertEqual(slot.center.x, 500, accuracy: 0.001)
        XCTAssertEqual(slot.scale, 1.15, accuracy: 0.001)
    }

    func testFrontIndexWrapsAroundNegativeRotation() {
        XCTAssertEqual(OverviewLayout.frontIndex(rotation: -0.6, count: 4), 3)
        XCTAssertEqual(OverviewLayout.frontIndex(rotation: 4.2, count: 4), 0)
    }

    func testShortestRotationToFront() {
        XCTAssertEqual(OverviewLayout.rotation(toFront: 3, from: 0.2, count: 4), -1, accuracy: 0.001)
        XCTAssertEqual(OverviewLayout.rotation(toFront: 1, from: 0.2, count: 4), 1, accuracy: 0.001)
    }

    func testNearestSlotFindsTheFrontCard() {
        let front = OverviewLayout.slot(index: 0, count: 5, rotation: 0, in: size).center
        XCTAssertEqual(OverviewLayout.nearestSlot(to: front, count: 5, rotation: 0, in: size), 0)
    }

    func testMovedKeepsOthersInOrder() {
        XCTAssertEqual(OverviewLayout.moved(["a", "b", "c"], key: "a", to: 2), ["b", "c", "a"])
        XCTAssertEqual(OverviewLayout.moved(["a", "b", "c"], key: "c", to: 0), ["c", "a", "b"])
        XCTAssertEqual(OverviewLayout.moved(["a", "b"], key: "z", to: 0), ["a", "b"])
    }

    func testCardSizeKeepsAspectInsideBox() {
        let wide = OverviewLayout.cardSize(aspect: 2, count: 5, in: size)
        XCTAssertEqual(wide.width / wide.height, 2, accuracy: 0.001)
        let box = OverviewLayout.cardBox(count: 5, in: size)
        XCTAssertLessThanOrEqual(wide.width, box.width + 0.001)
        XCTAssertLessThanOrEqual(wide.height, box.height + 0.001)
    }

    func testCardsShrinkSoManyWindowsStillFitTheRing() {
        let few = OverviewLayout.cardBox(count: 3, in: size)
        let many = OverviewLayout.cardBox(count: 10, in: size)
        XCTAssertLessThan(many.width, few.width)
    }

    func testFiveCardsNeverOverlapAndStayOnScreen() {
        let n = 5
        let box = OverviewLayout.cardBox(count: n, in: size)
        let slots = (0..<n).map { OverviewLayout.slot(index: $0, count: n, rotation: 0, in: size) }
        let rects = slots.map {
            CGRect(x: $0.center.x - box.width * $0.scale / 2, y: $0.center.y - box.height * $0.scale / 2,
                   width: box.width * $0.scale, height: box.height * $0.scale)
        }
        for i in 0..<n {
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(rects[i]))
            for j in (i + 1)..<n { XCTAssertFalse(rects[i].intersects(rects[j]), "cards \(i) and \(j) overlap") }
        }
    }
}
