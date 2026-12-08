import XCTest
@testable import Direttur

@MainActor
final class ConfigMigrationTests: XCTestCase {

    private func roundTrip(_ config: DiretturConfig) throws -> DiretturConfig {
        try PreferencesStore.decode(JSONEncoder().encode(config))
    }

    func testVersionTwoFilesUpgradeToTheCurrentVersion() throws {
        var config = DiretturConfig()
        config.version = 2
        let upgraded = try roundTrip(config)
        XCTAssertEqual(upgraded.version, 7)
        XCTAssertFalse(upgraded.strip.enabled, "The strip stays off for upgraded configurations")
        XCTAssertFalse(upgraded.shelf.enabled, "The shelf stays off for upgraded configurations")
    }

    func testVersionThreeFilesGainTheShelfSection() throws {
        let encoded = try JSONEncoder().encode(DiretturConfig())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["version"] = 3
        object.removeValue(forKey: "shelf")
        let old = try JSONSerialization.data(withJSONObject: object)
        let upgraded = try PreferencesStore.decode(old)
        XCTAssertEqual(upgraded.version, 7)
        XCTAssertEqual(upgraded.shelf, ShelfConfig())
    }

    func testVersionFourFilesKeepOnlyTheEverydayShortcuts() throws {
        var config = DiretturConfig()
        config.version = 4
        config.windows.shortcuts = WindowShortcut.rectangleDefaults
        config.strip.shortcuts = StripShortcut.suggested
        config.shelf.shortcut = ShelfConfig.previousDefaultShortcut
        config.general.pauseShortcut = GeneralConfig.previousDefaultPauseShortcut
        var profile = KeyboardProfile()
        profile.simpleRemaps = [SimpleRemap(from: KeySpec(key: "caps_lock", modifiers: []),
                                            to: KeySpec(key: "escape", modifiers: []))]
        profile.complexModifications = [ComplexModification(
            id: "cmd_tap_escape", description: "Left Cmd alone → Escape", type: .tapHold,
            from: KeySpec(key: "left_cmd", modifiers: []), tap: KeySpec(key: "escape", modifiers: []),
            hold: KeySpec(key: "left_cmd", modifiers: []))]
        config.keyboard.profiles = [profile]
        config.mouse.gestureMappings = [MouseGestureMapping(button: 3, clickAction: .back),
                                        MouseGestureMapping(button: 4, clickAction: .forward)]

        let upgraded = try roundTrip(config)

        XCTAssertEqual(upgraded.version, 7)
        XCTAssertEqual(Set(upgraded.windows.shortcuts.map(\.action)), WindowShortcut.defaultActions)
        XCTAssertTrue(upgraded.strip.shortcuts.isEmpty)
        XCTAssertNil(upgraded.shelf.shortcut)
        XCTAssertNil(upgraded.general.pauseShortcut)
        XCTAssertTrue(upgraded.keyboard.profiles[0].simpleRemaps.isEmpty)
        XCTAssertTrue(upgraded.keyboard.profiles[0].complexModifications.isEmpty)
        XCTAssertTrue(upgraded.mouse.gestureMappings.isEmpty)
    }

    func testVersionFiveFilesKeepShortcutsAddedBack() throws {
        var config = DiretturConfig()
        config.strip.shortcuts = StripShortcut.suggested
        config.general.pauseShortcut = GeneralConfig.previousDefaultPauseShortcut
        let saved = try roundTrip(config)
        XCTAssertEqual(saved.strip.shortcuts, StripShortcut.suggested)
        XCTAssertEqual(saved.general.pauseShortcut, GeneralConfig.previousDefaultPauseShortcut)
    }

    func testShelfSettingsSurviveSaving() throws {
        var config = DiretturConfig()
        config.shelf.enabled = true
        config.shelf.hoverTrigger = true
        config.shelf.retention = .forever
        config.shelf.shortcut = nil
        XCTAssertEqual(try roundTrip(config).shelf, config.shelf)
    }

    func testShelfShortcutNeedsAModifier() {
        var config = DiretturConfig()
        config.shelf.shortcut = KeySpec(key: "s", modifiers: [])
        XCTAssertThrowsError(try config.validate())
    }

    func testShelfShortcutOverlapIsReported() {
        var config = DiretturConfig()
        config.shelf.enabled = true
        config.general.pauseShortcut = KeySpec(key: "p", modifiers: ["ctrl", "option"])
        config.shelf.shortcut = config.general.pauseShortcut
        XCTAssertTrue(config.inputWarnings.contains { $0.contains("shelf shortcut") })
    }

    func testFilesWithoutAPauseShortcutGetTheDefault() throws {
        let data = Data(#"{"launch_at_login":true,"show_menu_bar_icon":true,"check_for_updates":true}"#.utf8)
        let general = try JSONDecoder().decode(GeneralConfig.self, from: data)
        XCTAssertTrue(general.launchAtLogin)
        XCTAssertEqual(general.pauseShortcut, GeneralConfig.defaultPauseShortcut)
    }

    func testClearedPauseShortcutSurvivesSaving() throws {
        var config = DiretturConfig()
        config.general.pauseShortcut = nil
        XCTAssertNil(try roundTrip(config).general.pauseShortcut)

        config.general.pauseShortcut = KeySpec(key: "q", modifiers: ["ctrl", "cmd"])
        XCTAssertEqual(try roundTrip(config).general.pauseShortcut, KeySpec(key: "q", modifiers: ["ctrl", "cmd"]))
    }

    func testPauseShortcutNeedsAModifier() {
        var config = DiretturConfig()
        config.general.pauseShortcut = KeySpec(key: "p", modifiers: [])
        XCTAssertThrowsError(try config.validate())
    }

    func testPauseShortcutOverlapIsReported() {
        var config = DiretturConfig()
        config.general.pauseShortcut = KeySpec(key: "left", modifiers: ["ctrl", "option"])
        XCTAssertTrue(config.inputWarnings.contains { $0.contains("pause shortcut") })
    }

    func testUntouchedOlderStripShortcutsBecomeTheCurrentDefaults() throws {
        // The ⌃⌘ set from before "Show Pinned Window", never customised: replaced by today's defaults (none).
        let data = try versionFiveData(stripShortcuts: StripShortcut.suggested.filter { $0.action != .recallPinned })
        XCTAssertEqual(try PreferencesStore.decode(data).strip.shortcuts, StripShortcut.defaults)
    }

    func testSuggestedStripShortcutsSurviveSaving() throws {
        var config = DiretturConfig()
        config.strip.shortcuts = StripShortcut.suggested
        XCTAssertEqual(try roundTrip(config).strip.shortcuts, StripShortcut.suggested)
    }

    func testCustomisedStripShortcutsAreLeftAlone() throws {
        var config = DiretturConfig()
        config.strip.shortcuts = [.init(action: .focusLeft, key: "h", modifiers: ["ctrl", "cmd"])]
        XCTAssertEqual(try roundTrip(config).strip.shortcuts, config.strip.shortcuts)
    }

    func testStripShortcutsFromTheOldThreeModifierDefaultsAreMigrated() throws {
        let base = ["ctrl", "option", "shift"]
        let old: [StripShortcut] = [
            .init(action: .focusLeft, key: "left", modifiers: base),
            .init(action: .focusRight, key: "right", modifiers: base),
            .init(action: .moveLeft, key: "left", modifiers: base + ["cmd"]),
            .init(action: .moveRight, key: "right", modifiers: base + ["cmd"]),
            .init(action: .cycleWidth, key: "r", modifiers: base),
            .init(action: .centerWindow, key: "c", modifiers: base),
            .init(action: .toggleFloating, key: "f", modifiers: base),
        ]
        let upgraded = try PreferencesStore.decode(try versionFiveData(stripShortcuts: old))
        XCTAssertEqual(upgraded.strip.shortcuts, StripShortcut.defaults)
    }

    // MARK: - Version 6: one bindings list

    /// A version 5 file: the old per-module `strip.shortcuts` list instead of the `bindings` list.
    private func versionFiveData(stripShortcuts: [StripShortcut]) throws -> Data {
        var object = try baseObject()
        object["version"] = 5
        object.removeValue(forKey: "bindings")
        var strip = try XCTUnwrap(object["strip"] as? [String: Any])
        strip["shortcuts"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stripShortcuts))
        object["strip"] = strip
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func baseObject() throws -> [String: Any] {
        let encoded = try JSONEncoder().encode(DiretturConfig())
        return try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    }

    func testVersionFiveFilesBecomeVersionSixAndKeepTheirShortcuts() throws {
        let data = try versionFiveData(stripShortcuts: StripShortcut.suggested)
        let upgraded = try PreferencesStore.decode(data)
        XCTAssertEqual(upgraded.version, 7)
        XCTAssertEqual(upgraded.strip.shortcuts, StripShortcut.suggested)
        XCTAssertEqual(Set(upgraded.windows.shortcuts.map(\.action)), WindowShortcut.defaultActions)
    }

    func testVersionSixFilesKeepShortcutsOnlyInTheBindingsList() throws {
        var config = DiretturConfig()
        config.strip.shortcuts = StripShortcut.suggested
        config.mouse.gestureMappings = [.preset(.spacesAndMissionControl, button: 3)]
        let encoded = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(object["bindings"])
        XCTAssertNil((object["windows"] as? [String: Any])?["shortcuts"])
        XCTAssertNil((object["strip"] as? [String: Any])?["shortcuts"])
        XCTAssertNil((object["keyboard"] as? [String: Any])?["profiles"])
        XCTAssertNil((object["mouse"] as? [String: Any])?["gesture_mappings"])
        XCTAssertNil((object["mouse"] as? [String: Any])?["button_mappings"])
        XCTAssertNil((object["general"] as? [String: Any])?["pause_shortcut"])
        XCTAssertNil((object["shelf"] as? [String: Any])?["shortcut"])
    }

    func testOlderFilesWithSeveralProfilesKeepOnlyTheActiveOne() throws {
        var first = KeyboardProfile(id: "a", name: "A")
        first.simpleRemaps = [SimpleRemap(id: "ra", from: KeySpec(key: "a", modifiers: []),
                                          to: KeySpec(key: "b", modifiers: []))]
        var second = KeyboardProfile(id: "b", name: "B")
        second.simpleRemaps = [SimpleRemap(id: "rb", from: KeySpec(key: "c", modifiers: []),
                                           to: KeySpec(key: "d", modifiers: []))]

        var object = try baseObject()
        object["version"] = 5
        object.removeValue(forKey: "bindings")
        object["keyboard"] = [
            "enabled": true,
            "active_profile": "b",
            "profiles": try JSONSerialization.jsonObject(with: JSONEncoder().encode([first, second])),
        ] as [String: Any]
        let upgraded = try PreferencesStore.decode(try JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(upgraded.version, 7)

        // Saving writes the one list, so only the active profile's rules survive.
        let saved = try roundTrip(upgraded)
        XCTAssertEqual(saved.keyboard.profiles.count, 1)
        XCTAssertEqual(saved.keyboard.profiles[0].simpleRemaps.map(\.from), [KeySpec(key: "c", modifiers: [])])
    }

    // MARK: - Quit on close

    func testOlderWindowSettingsLeaveQuitOnCloseOff() throws {
        let windows = try JSONDecoder().decode(WindowsConfig.self, from: Data("{}".utf8))
        XCTAssertFalse(windows.quitOnClose)
        XCTAssertEqual(windows.quitOnCloseExcluded, ["com.apple.finder"])
    }

    func testQuitOnCloseSurvivesSaving() throws {
        var windows = WindowsConfig()
        windows.quitOnClose = true
        windows.quitOnCloseExcluded = ["com.apple.finder", "com.apple.Music"]
        let saved = try JSONDecoder().decode(WindowsConfig.self, from: JSONEncoder().encode(windows))
        XCTAssertTrue(saved.quitOnClose)
        XCTAssertEqual(saved.quitOnCloseExcluded, ["com.apple.finder", "com.apple.Music"])
    }

    // MARK: - Version 7: display moves

    private func hasDisplayMove(_ config: DiretturConfig, _ action: WindowAction, key: String) -> Bool {
        config.windows.shortcuts.contains {
            $0.action == action && $0.key == key && Set($0.modifiers) == ["ctrl", "option", "cmd"]
        }
    }

    func testVersionSixFilesGainTheDisplayMoveKeys() throws {
        var config = DiretturConfig()
        config.version = 6
        config.windows.shortcuts = []
        let upgraded = try roundTrip(config)
        XCTAssertEqual(upgraded.version, 7)
        XCTAssertTrue(hasDisplayMove(upgraded, .moveToPrevDisplay, key: "left"))
        XCTAssertTrue(hasDisplayMove(upgraded, .moveToNextDisplay, key: "right"))
    }

    func testTheDisplayMoveKeysDoNotTakeAKeyThatIsAlreadyBound() throws {
        var config = DiretturConfig()
        config.version = 6
        config.windows.shortcuts = [WindowShortcut(action: .leftHalf, key: "left", modifiers: ["ctrl", "option", "cmd"])]
        let upgraded = try roundTrip(config)
        XCTAssertFalse(hasDisplayMove(upgraded, .moveToPrevDisplay, key: "left"))
        XCTAssertTrue(hasDisplayMove(upgraded, .moveToNextDisplay, key: "right"))
        XCTAssertEqual(upgraded.windows.shortcuts.filter { $0.key == "left" }.map(\.action), [.leftHalf])
    }

    func testADisplayMoveBindingKeepsItsKeysWhenTheFileIsLoadedAgain() throws {
        var config = DiretturConfig()
        config.windows.shortcuts = [WindowShortcut(action: .moveToNextDisplay, key: "right", modifiers: ["ctrl", "option", "cmd"])]
        let reloaded = try roundTrip(try roundTrip(config))
        XCTAssertEqual(reloaded.windows.shortcuts.map(\.action), [.moveToNextDisplay])
        XCTAssertTrue(hasDisplayMove(reloaded, .moveToNextDisplay, key: "right"))
    }
}

/// The config watcher ignores directory writes unless config.json itself changed (strip-state.json
/// lives in the same directory and is rewritten often).
final class ConfigFileSignatureTests: XCTestCase {
    func testSignatureChangesOnlyWhenTheFileChanges() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("direttur-signature-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("config.json")

        XCTAssertNil(PreferencesStore.fileSignature(config))
        try Data("{}".utf8).write(to: config)
        let first = PreferencesStore.fileSignature(config)
        XCTAssertNotNil(first)

        // Another file in the same directory leaves the signature alone.
        try Data("x".utf8).write(to: directory.appendingPathComponent("strip-state.json"), options: .atomic)
        XCTAssertEqual(PreferencesStore.fileSignature(config), first)

        // Replacing config.json (as editors and atomic saves do) gives a new signature.
        try Data("{ }".utf8).write(to: config, options: .atomic)
        XCTAssertNotEqual(PreferencesStore.fileSignature(config), first)
    }
}
