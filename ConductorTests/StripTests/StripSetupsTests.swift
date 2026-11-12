import XCTest
@testable import Conductor

final class StripSetupsTests: XCTestCase {

    private func item(_ key: String, app: String = "app", title: String = "", width: Double = 0.5) -> StripItem {
        StripItem(key: key, bundleId: app, title: title, widthFraction: width)
    }

    func testSetupKeyIgnoresDisplayOrder() {
        XCTAssertEqual(StripSetups.key(for: ["b", "a"]), StripSetups.key(for: ["a", "b"]))
        XCTAssertNotEqual(StripSetups.key(for: ["a"]), StripSetups.key(for: ["a", "b"]))
    }

    func testWindowsGoBackToTheirDisplayOrderAndWidth() {
        // Undocked: everything ended up on the laptop.
        let current = ["laptop": [item("a"), item("b"), item("c")]]
        // Last time the external display was connected: b and a there (in that order), c on the laptop.
        let saved = ["external": [item("b", width: 0.67), item("a")], "laptop": [item("c")]]

        let result = StripSetups.arrange(current: current, saved: saved, connected: ["laptop", "external"])

        XCTAssertEqual(result["external"]?.map(\.key), ["b", "a"])
        XCTAssertEqual(result["external"]?.first?.widthFraction, 0.67)
        XCTAssertEqual(result["laptop"]?.map(\.key), ["c"])
    }

    func testReopenedWindowsMatchByAppAndTitleThenByApp() {
        let current = ["laptop": [item("new1", app: "mail", title: "Inbox"), item("new2", app: "notes", title: "x")]]
        let saved = ["external": [item("old1", app: "notes", title: "y"), item("old2", app: "mail", title: "Inbox")]]

        let result = StripSetups.arrange(current: current, saved: saved, connected: ["laptop", "external"])

        XCTAssertEqual(result["external"]?.map(\.key), ["new2", "new1"])
        XCTAssertEqual(result["laptop"]?.map(\.key) ?? [], [])
    }

    func testWindowsTheLayoutDoesntKnowStayPutOrGoToTheMainDisplay() {
        let current = ["laptop": [item("a"), item("fresh", app: "other")], "gone": [item("orphan", app: "x")]]
        let saved = ["laptop": [item("a")]]

        let result = StripSetups.arrange(current: current, saved: saved, connected: ["laptop"])

        XCTAssertEqual(result["laptop"]?.map(\.key), ["a", "fresh", "orphan"])
        XCTAssertNil(result["gone"])
    }

    func testVersionOneFilesStillLoad() throws {
        let json = #"{"version":1,"displays":{"main":{"items":[],"offset":0}}}"#
        let snapshot = try JSONDecoder().decode(StripSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.version, 1)
        XCTAssertNotNil(snapshot.layout(forSetup: "anything"), "A version 1 layout counts for whatever is connected")
        XCTAssertTrue(snapshot.setups.isEmpty)
    }

    // MARK: - Display id migration

    func testMigratedKeyReplacesOldIdsAndSortsAgain() {
        let map = ["old-b": "UUID-A", "old-a": "UUID-Z"]
        XCTAssertEqual(StripSetups.migratedKey("old-a+old-b", using: map), "UUID-A+UUID-Z")
        XCTAssertEqual(StripSetups.migratedKey("keep", using: map), "keep")
        XCTAssertEqual(StripSetups.migratedKey("", using: map), "")
    }

    func testSnapshotMigrationRenamesDisplaysAndSetups() {
        let state = StripSnapshot.DisplayState(items: [item("a")], offset: 0)
        let snapshot = StripSnapshot(displays: ["old": state], setup: "old",
                                     setups: ["old": ["old": state], "other+old": ["other": state]])
        let moved = snapshot.migratingDisplayIDs(["old": "NEW"])
        XCTAssertEqual(Array(moved.displays.keys), ["NEW"])
        XCTAssertEqual(moved.setup, "NEW")
        XCTAssertEqual(Set(moved.setups.keys), ["NEW", "NEW+other"])
        XCTAssertEqual(snapshot.migratingDisplayIDs([:]), snapshot)
    }

    func testMigratedDisplayListKeepsOrderAndDropsDuplicates() {
        let map = ["old1": "N1", "old2": "N1"]
        XCTAssertEqual(StripDisplays.migrated(["old1", "x", "old2"], using: map), ["N1", "x"])
    }
}
