import AppKit
import XCTest
@testable import XToolsKit

final class XToolsKitTests: XCTestCase {
    func testEveryAppHasDistinctNameAndAccent() {
        let apps = XToolsApp.allCases
        XCTAssertEqual(Set(apps.map(\.name)).count, apps.count)
        XCTAssertEqual(Set(apps.map { $0.accentHex.light }).count, apps.count)
    }

    func testAccentAdaptsToAppearance() throws {
        let color = XToolsApp.spazju.nsAccent
        var light = NSColor.clear, dark = NSColor.clear
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { light = color.usingColorSpace(.sRGB)! }
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance { dark = color.usingColorSpace(.sRGB)! }
        XCTAssertNotEqual(light, dark)
    }

    func testMoveRunsOnceAndKeepsExistingDestination() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("xtools-\(UUID().uuidString)")
        let old = root.appendingPathComponent("Old"), new = root.appendingPathComponent("New")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: old.appendingPathComponent("config.json"))
        let suite = "xtools-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { try? fm.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }

        let report = LegacyMigration.run([.move(from: old, to: new)], defaults: defaults)
        XCTAssertEqual(report.moved.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: new.appendingPathComponent("config.json").path))
        XCTAssertFalse(fm.fileExists(atPath: old.path))

        // A second run does nothing, even if the old folder comes back.
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        XCTAssertFalse(LegacyMigration.run([.move(from: old, to: new)], defaults: defaults).didAnything)
    }
}
