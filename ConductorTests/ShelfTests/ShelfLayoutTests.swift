import XCTest
@testable import Conductor

final class ShelfLayoutTests: XCTestCase {

    private let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    private var tab: CGRect { NotchGeometry.tab(screenFrame: screen, safeAreaTop: 0, auxiliaryLeft: nil, auxiliaryRight: nil, menuBarHeight: 24) }

    func testTrayHangsFromTheTopEdgeCentredOnTheTab() {
        let tray = ShelfLayout.trayFrame(tab: tab, screenFrame: screen, itemCount: 0)
        XCTAssertEqual(tray.maxY, screen.maxY, accuracy: 0.001)
        XCTAssertEqual(tray.midX, tab.midX, accuracy: 0.001)
        XCTAssertEqual(tray.height, ShelfLayout.trayHeight(tabHeight: tab.height), accuracy: 0.001)
    }

    func testTrayGrowsWithItemsUpToALimit() {
        let empty = ShelfLayout.trayFrame(tab: tab, screenFrame: screen, itemCount: 0).width
        let some = ShelfLayout.trayFrame(tab: tab, screenFrame: screen, itemCount: 6).width
        let lots = ShelfLayout.trayFrame(tab: tab, screenFrame: screen, itemCount: 200).width
        XCTAssertEqual(empty, ShelfLayout.minimumWidth(tab: tab), "Just wide enough for the header beside the notch")
        XCTAssertGreaterThan(some, empty)
        XCTAssertEqual(lots, ShelfLayout.maxTrayWidth)
    }

    func testTrayNeverLeavesANarrowScreen() {
        let narrow = CGRect(x: 100, y: 0, width: 400, height: 800)
        let narrowTab = NotchGeometry.tab(screenFrame: narrow, safeAreaTop: 0, auxiliaryLeft: nil, auxiliaryRight: nil, menuBarHeight: 24)
        let tray = ShelfLayout.trayFrame(tab: narrowTab, screenFrame: narrow, itemCount: 50)
        XCTAssertGreaterThanOrEqual(tray.minX, narrow.minX)
        XCTAssertLessThanOrEqual(tray.maxX, narrow.maxX)
    }

    func testTrayIsClampedWhenTheTabIsNearAnEdge() {
        let offCentre = CGRect(x: 40, y: screen.maxY - 24, width: 200, height: 24)
        let tray = ShelfLayout.trayFrame(tab: offCentre, screenFrame: screen, itemCount: 10)
        XCTAssertGreaterThanOrEqual(tray.minX, screen.minX)
    }

    func testDragNearTheTopCentreOpensTheTray() {
        XCTAssertTrue(ShelfLayout.isNearTab(CGPoint(x: screen.midX, y: screen.maxY), tab: tab, screenFrame: screen))
        XCTAssertTrue(ShelfLayout.isNearTab(CGPoint(x: screen.midX + 150, y: screen.maxY - 60), tab: tab, screenFrame: screen))
    }

    func testDragAwayFromTheTopCentreDoesNot() {
        XCTAssertFalse(ShelfLayout.isNearTab(CGPoint(x: screen.midX, y: screen.maxY - 300), tab: tab, screenFrame: screen))
        XCTAssertFalse(ShelfLayout.isNearTab(CGPoint(x: screen.midX + 600, y: screen.maxY - 5), tab: tab, screenFrame: screen))
        XCTAssertFalse(ShelfLayout.isNearTab(CGPoint(x: 5000, y: screen.maxY), tab: tab, screenFrame: screen))
    }

    func testThePointerOnTheTopEdgeCountsAsOnTheTab() {
        XCTAssertTrue(ShelfLayout.isOnTab(CGPoint(x: screen.midX, y: screen.maxY), tab: tab))
        XCTAssertFalse(ShelfLayout.isOnTab(CGPoint(x: screen.midX, y: screen.maxY - 100), tab: tab))
        XCTAssertFalse(ShelfLayout.isOnTab(CGPoint(x: screen.midX + 400, y: screen.maxY), tab: tab))
    }

    func testTrayHitAreaHasSlack() {
        let tray = ShelfLayout.trayFrame(tab: tab, screenFrame: screen, itemCount: 3)
        XCTAssertTrue(ShelfLayout.isInsideTray(CGPoint(x: tray.midX, y: tray.minY - 5), tray: tray))
        XCTAssertFalse(ShelfLayout.isInsideTray(CGPoint(x: tray.midX, y: tray.minY - 50), tray: tray))
    }
}
