import XCTest
@testable import Conductor

@MainActor
final class ConfigMigrationTests: XCTestCase {

    private func roundTrip(_ config: ConductorConfig) throws -> ConductorConfig {
        try PreferencesStore.decode(JSONEncoder().encode(config))
    }

    func testVersionTwoFilesUpgradeToVersionThree() throws {
        var config = ConductorConfig()
        config.version = 2
        let upgraded = try roundTrip(config)
        XCTAssertEqual(upgraded.version, 3)
        XCTAssertFalse(upgraded.strip.enabled, "The strip stays off for upgraded configurations")
    }

    func testFilesWithoutAPauseShortcutGetTheDefault() throws {
        let data = Data(#"{"launch_at_login":true,"show_menu_bar_icon":true,"check_for_updates":true}"#.utf8)
        let general = try JSONDecoder().decode(GeneralConfig.self, from: data)
        XCTAssertTrue(general.launchAtLogin)
        XCTAssertEqual(general.pauseShortcut, GeneralConfig.defaultPauseShortcut)
    }

    func testClearedPauseShortcutSurvivesSaving() throws {
        var config = ConductorConfig()
        config.general.pauseShortcut = nil
        XCTAssertNil(try roundTrip(config).general.pauseShortcut)

        config.general.pauseShortcut = KeySpec(key: "q", modifiers: ["ctrl", "cmd"])
        XCTAssertEqual(try roundTrip(config).general.pauseShortcut, KeySpec(key: "q", modifiers: ["ctrl", "cmd"]))
    }

    func testPauseShortcutNeedsAModifier() {
        var config = ConductorConfig()
        config.general.pauseShortcut = KeySpec(key: "p", modifiers: [])
        XCTAssertThrowsError(try config.validate())
    }

    func testPauseShortcutOverlapIsReported() {
        var config = ConductorConfig()
        config.general.pauseShortcut = KeySpec(key: "left", modifiers: ["ctrl", "option"])
        XCTAssertTrue(config.inputWarnings.contains { $0.contains("pause shortcut") })
    }

    func testUntouchedStripShortcutsGainShowPinnedWindow() throws {
        var config = ConductorConfig()
        config.strip.shortcuts = StripShortcut.defaults.filter { $0.action != .recallPinned }
        let migrated = try roundTrip(config).strip.shortcuts
        XCTAssertEqual(Set(migrated.map(\.action)), Set(StripShortcut.defaults.map(\.action)))
        XCTAssertEqual(migrated.first { $0.action == .recallPinned }?.modifiers, ["ctrl", "cmd", "shift"])
    }

    func testCustomisedStripShortcutsAreLeftAlone() throws {
        var config = ConductorConfig()
        config.strip.shortcuts = [.init(action: .focusLeft, key: "h", modifiers: ["ctrl", "cmd"])]
        XCTAssertEqual(try roundTrip(config).strip.shortcuts, config.strip.shortcuts)
    }

    func testStripShortcutsFromTheOldThreeModifierDefaultsAreMigrated() throws {
        var config = ConductorConfig()
        let base = ["ctrl", "option", "shift"]
        config.strip.shortcuts = [
            .init(action: .focusLeft, key: "left", modifiers: base),
            .init(action: .focusRight, key: "right", modifiers: base),
            .init(action: .moveLeft, key: "left", modifiers: base + ["cmd"]),
            .init(action: .moveRight, key: "right", modifiers: base + ["cmd"]),
            .init(action: .cycleWidth, key: "r", modifiers: base),
            .init(action: .centerWindow, key: "c", modifiers: base),
            .init(action: .toggleFloating, key: "f", modifiers: base),
        ]
        XCTAssertEqual(try roundTrip(config).strip.shortcuts, StripShortcut.defaults)
    }
}
