import XCTest
@testable import Conductor

final class NotchGeometryTests: XCTestCase {

    func testDisplayWithoutANotchGetsACentredVirtualTab() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let tab = NotchGeometry.tab(screenFrame: screen, safeAreaTop: 0, auxiliaryLeft: nil, auxiliaryRight: nil, menuBarHeight: 24)
        XCTAssertEqual(tab.width, NotchGeometry.virtualWidth)
        XCTAssertEqual(tab.height, 24)
        XCTAssertEqual(tab.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(tab.maxY, screen.maxY, accuracy: 0.001)
    }

    func testVirtualTabOnASecondDisplayStaysOnThatDisplay() {
        let screen = CGRect(x: 1512, y: 200, width: 1920, height: 1080)
        let tab = NotchGeometry.tab(screenFrame: screen, safeAreaTop: 0, auxiliaryLeft: nil, auxiliaryRight: nil, menuBarHeight: 24)
        XCTAssertEqual(tab.midX, screen.midX, accuracy: 0.001)
        XCTAssertEqual(tab.maxY, screen.maxY, accuracy: 0.001)
    }

    func testRealNotchIsTheGapBetweenTheTwoAuxiliaryAreas() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let left = CGRect(x: 0, y: 950, width: 656, height: 32)
        let right = CGRect(x: 856, y: 950, width: 656, height: 32)
        let tab = NotchGeometry.tab(screenFrame: screen, safeAreaTop: 32, auxiliaryLeft: left, auxiliaryRight: right, menuBarHeight: 24)
        XCTAssertEqual(tab, CGRect(x: 656, y: 950, width: 200, height: 32))
    }

    func testTinyMenuBarStillGivesAUsableTab() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let tab = NotchGeometry.tab(screenFrame: screen, safeAreaTop: 0, auxiliaryLeft: nil, auxiliaryRight: nil, menuBarHeight: 0)
        XCTAssertGreaterThanOrEqual(tab.height, 22)
    }
}
