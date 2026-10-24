import XCTest
@testable import Conductor

final class StripModelTests: XCTestCase {

    private func item(_ key: String, fraction: Double = 0.5) -> StripItem {
        StripItem(key: key, bundleId: "com.example.\(key)", title: key, widthFraction: fraction)
    }

    private func strip(_ keys: [String], focused: String? = nil) -> Strip {
        var s = Strip()
        for key in keys { s.insert(item(key), at: s.items.count, focus: false) }
        s.focusedKey = focused ?? keys.first
        return s
    }

    private func keys(_ s: Strip) -> [String] { s.items.map(\.key) }

    func testNewWindowOpensRightOfFocused() {
        var s = strip(["a", "b", "c"], focused: "a")
        s.insert(item("d"))
        XCTAssertEqual(keys(s), ["a", "d", "b", "c"])
        XCTAssertEqual(s.focusedKey, "d")
    }

    func testInsertWithoutFocusAppends() {
        var s = Strip()
        s.insert(item("a"))
        s.insert(item("b"))
        XCTAssertEqual(keys(s), ["a", "b"])
    }

    func testDuplicateInsertIgnored() {
        var s = strip(["a"])
        s.insert(item("a"))
        XCTAssertEqual(s.items.count, 1)
    }

    func testRestoreInsertDoesNotStealFocus() {
        var s = strip(["a", "b"], focused: "a")
        s.insert(item("c"), at: 1, focus: false)
        XCTAssertEqual(keys(s), ["a", "c", "b"])
        XCTAssertEqual(s.focusedKey, "a")
    }

    func testRemovingFocusedWindowFocusesNeighbourThatTakesItsPlace() {
        var s = strip(["a", "b", "c"], focused: "b")
        s.remove(key: "b")
        XCTAssertEqual(keys(s), ["a", "c"])
        XCTAssertEqual(s.focusedKey, "c")
    }

    func testRemovingLastWindowFocusesPrevious() {
        var s = strip(["a", "b", "c"], focused: "c")
        s.remove(key: "c")
        XCTAssertEqual(s.focusedKey, "b")
    }

    func testRemovingUnfocusedWindowKeepsFocus() {
        var s = strip(["a", "b", "c"], focused: "a")
        s.remove(key: "c")
        XCTAssertEqual(s.focusedKey, "a")
    }

    func testRemovingOnlyWindowClearsFocus() {
        var s = strip(["a"])
        s.remove(key: "a")
        XCTAssertNil(s.focusedKey)
        XCTAssertTrue(s.items.isEmpty)
    }

    func testFocusMovementClampsAtEnds() {
        var s = strip(["a", "b", "c"], focused: "b")
        XCTAssertEqual(s.moveFocus(by: 1), "c")
        XCTAssertEqual(s.moveFocus(by: 1), "c")
        XCTAssertEqual(s.moveFocus(by: -1), "b")
        XCTAssertEqual(s.moveFocus(by: -5), "a")
    }

    func testFocusWithNothingFocusedStartsAtEdge() {
        var s = strip(["a", "b", "c"])
        s.focusedKey = nil
        XCTAssertEqual(s.moveFocus(by: 1), "a")
        s.focusedKey = nil
        XCTAssertEqual(s.moveFocus(by: -1), "c")
    }

    func testMoveFocusedWindowSwaps() {
        var s = strip(["a", "b", "c"], focused: "b")
        XCTAssertTrue(s.moveFocusedWindow(by: 1))
        XCTAssertEqual(keys(s), ["a", "c", "b"])
        XCTAssertFalse(s.moveFocusedWindow(by: 1))
        XCTAssertEqual(keys(s), ["a", "c", "b"])
    }

    func testMoveToIndex() {
        var s = strip(["a", "b", "c", "d"])
        s.move(key: "a", to: 2)
        XCTAssertEqual(keys(s), ["b", "c", "a", "d"])
        s.move(key: "d", to: 0)
        XCTAssertEqual(keys(s), ["d", "b", "c", "a"])
    }

    func testJumpFirstAndLast() {
        var s = strip(["a", "b", "c"], focused: "b")
        XCTAssertEqual(s.focusLast(), "c")
        XCTAssertEqual(s.focusFirst(), "a")
    }

    func testSetFraction() {
        var s = strip(["a", "b"])
        s.setFraction(1.0, for: "b")
        XCTAssertEqual(s.fractions, [0.5, 1.0])
    }

    func testOwnScreenItemTakesFullSlotButKeepsWindowWidth() {
        var s = strip(["a", "b"])
        s.items[0].ownScreen = true
        s.items[0].widthFraction = 0.6
        XCTAssertEqual(s.fractions, [1.0, 0.5])
        XCTAssertEqual(s.items[0].widthFraction, 0.6)
    }

    func testOldSavedItemsWithoutOwnScreenStillDecode() throws {
        let json = #"{"key":"a","bundleId":"x","title":"t","widthFraction":0.5}"#
        let decoded = try JSONDecoder().decode(StripItem.self, from: Data(json.utf8))
        XCTAssertFalse(decoded.ownScreen)
    }
}
