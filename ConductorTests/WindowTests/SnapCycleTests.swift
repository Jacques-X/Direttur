import XCTest
@testable import Conductor

final class SnapCycleTests: XCTestCase {

    private let screen = CGRect(x: 0, y: 0, width: 1200, height: 900)

    func testHalvesStepThroughHalfTwoThirdsThird() {
        XCTAssertEqual(SnapCycle.frame(for: .leftHalf, step: 0, visibleFrame: screen)?.width, 600)
        XCTAssertEqual(SnapCycle.frame(for: .leftHalf, step: 1, visibleFrame: screen)?.width, 800)
        XCTAssertEqual(SnapCycle.frame(for: .leftHalf, step: 2, visibleFrame: screen)?.width, 400)
        XCTAssertEqual(SnapCycle.frame(for: .leftHalf, step: 3, visibleFrame: screen)?.width, 600, "Wraps around")
    }

    func testRightAndTopHalvesStayAgainstTheirEdge() {
        let right = SnapCycle.frame(for: .rightHalf, step: 1, visibleFrame: screen)!
        XCTAssertEqual(right.maxX, screen.maxX)
        XCTAssertEqual(right.width, 800)
        let top = SnapCycle.frame(for: .topHalf, step: 2, visibleFrame: screen)!   // Quartz: top is maxY
        XCTAssertEqual(top.maxY, screen.maxY)
        XCTAssertEqual(top.height, 300)
    }

    func testOnlyAnUnmovedRepeatAdvances() {
        let target = CGRect(x: 0, y: 25, width: 600, height: 875)
        let last = SnapCycle.Last(windowId: "w", action: .leftHalf, step: 0, target: target, actual: nil)

        XCTAssertEqual(SnapCycle.nextStep(after: last, action: .leftHalf, windowId: "w", currentAXFrame: target), 1)
        XCTAssertEqual(SnapCycle.nextStep(after: last, action: .leftHalf, windowId: "w",
                                          currentAXFrame: target.offsetBy(dx: 2, dy: 0)), 1, "Within tolerance")
        XCTAssertEqual(SnapCycle.nextStep(after: last, action: .leftHalf, windowId: "w",
                                          currentAXFrame: target.offsetBy(dx: 80, dy: 0)), 0, "Moved since")
        XCTAssertEqual(SnapCycle.nextStep(after: last, action: .rightHalf, windowId: "w", currentAXFrame: target), 0)
        XCTAssertEqual(SnapCycle.nextStep(after: last, action: .leftHalf, windowId: "other", currentAXFrame: target), 0)
        XCTAssertEqual(SnapCycle.nextStep(after: nil, action: .leftHalf, windowId: "w", currentAXFrame: target), 0)
    }

    func testAnAppsMinimumSizeStillCountsAsARepeat() {
        let target = CGRect(x: 0, y: 25, width: 400, height: 875)
        let actual = CGRect(x: 0, y: 25, width: 520, height: 875)   // the app refused to get narrower
        let last = SnapCycle.Last(windowId: "w", action: .leftHalf, step: 2, target: target, actual: actual)
        XCTAssertEqual(SnapCycle.nextStep(after: last, action: .leftHalf, windowId: "w", currentAXFrame: actual), 3)
    }

    func testNeighbourDisplayInTheDirectionOfTravel() {
        let main = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let right = CGRect(x: 1200, y: 100, width: 1600, height: 1000)
        let above = CGRect(x: 100, y: 900, width: 1000, height: 800)   // Quartz: above means larger y
        let displays = [main, right, above]
        XCTAssertEqual(SnapCycle.neighbourIndex(of: main, toward: .rightHalf, among: displays), 1)
        XCTAssertNil(SnapCycle.neighbourIndex(of: main, toward: .leftHalf, among: displays))
        XCTAssertEqual(SnapCycle.neighbourIndex(of: main, toward: .topHalf, among: displays), 2)
        XCTAssertEqual(SnapCycle.neighbourIndex(of: right, toward: .leftHalf, among: displays), 0)
        XCTAssertEqual(SnapCycle.opposite(.leftHalf), .rightHalf)
    }
}
