import XCTest
import AppKit
@testable import Conductor

final class ImporterTests: XCTestCase {

    private func temporaryFile(_ name: String, contents: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    func testKarabinerSimpleAndTapHoldRules() throws {
        let json = #"""
        {
          "profiles": [{
            "simple_modifications": [
              { "from": { "key_code": "caps_lock" }, "to": [{ "key_code": "escape" }] }
            ],
            "complex_modifications": { "rules": [{ "manipulators": [{
              "type": "basic",
              "description": "Space cadet",
              "from": { "key_code": "left_shift" },
              "to_if_alone": [{ "key_code": "9" }],
              "to_if_held_down": [{ "key_code": "left_shift" }],
              "parameters": { "basic.to_if_alone_timeout_milliseconds": 180 }
            }, {
              "type": "mouse_motion_to_scroll"
            }]}]}
          }]
        }
        """#
        let url = try temporaryFile("karabiner.json", contents: Data(json.utf8))
        var config = ConductorConfig()
        let before = config.keyboard.currentProfile!.simpleRemaps.count

        let warnings = KarabinerImporter.run(from: url, into: &config)

        let profile = config.keyboard.currentProfile!
        XCTAssertEqual(profile.simpleRemaps.count, before + 1)
        XCTAssertEqual(profile.simpleRemaps.last?.from, KeySpec(key: "caps_lock", modifiers: []))
        XCTAssertEqual(profile.simpleRemaps.last?.to, KeySpec(key: "escape", modifiers: []))
        let rule = try XCTUnwrap(profile.complexModifications.last)
        XCTAssertEqual(rule.type, .tapHold)
        XCTAssertEqual(rule.from.key, "left_shift")
        XCTAssertEqual(rule.tap?.key, "9")
        XCTAssertEqual(rule.tapThresholdMs, 180)
        XCTAssertEqual(warnings.count, 1, "The unsupported manipulator is reported")
    }

    func testKarabinerParseFailureIsReported() throws {
        let url = try temporaryFile("karabiner.json", contents: Data("not json".utf8))
        var config = ConductorConfig()
        XCTAssertFalse(KarabinerImporter.run(from: url, into: &config).isEmpty)
    }

    func testRectangleShortcuts() throws {
        let flags = NSEvent.ModifierFlags([.control, .option]).rawValue
        let json = #"{"shortcuts":{"leftHalf":{"keyCode":123,"modifierFlags":\#(flags)},"unknownAction":{"keyCode":1,"modifierFlags":0}}}"#
        let url = try temporaryFile("RectangleConfig.json", contents: Data(json.utf8))
        var config = ConductorConfig()

        RectangleImporter.run(from: url, into: &config)

        XCTAssertEqual(config.windows.shortcuts.count, 1)
        XCTAssertEqual(config.windows.shortcuts.first?.action, .leftHalf)
        XCTAssertEqual(config.windows.shortcuts.first?.key, "left")
        XCTAssertEqual(Set(config.windows.shortcuts.first?.modifiers ?? []), ["ctrl", "option"])
    }

    func testMacMouseFixButtonsBecomeGestureMappings() throws {
        let plist: [String: Any] = [
            "MFScrollConfig": ["smoothEnabled": false, "scrollSpeedMultiplier": 9.0],
            "MFButtonConfig": [["button": 3, "action": "middleClick"], ["button": 5, "action": "missionControl"]],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let url = try temporaryFile("config.plist", contents: data)
        var config = ConductorConfig()
        config.mouse.gestureMappings = [MouseGestureMapping(button: 3, clickAction: .back)]

        MacMouseFixImporter.run(from: url, into: &config)

        XCTAssertFalse(config.mouse.smoothScrolling.enabled)
        XCTAssertEqual(config.mouse.smoothScrolling.speedMultiplier, 3.0, "Speed is clamped")
        let byButton = Dictionary(uniqueKeysWithValues: config.mouse.gestureMappings.map { ($0.button, $0.clickAction) })
        XCTAssertEqual(byButton[3], .middleClick, "The imported mapping replaces the existing one")
        XCTAssertEqual(byButton[5], .missionControl)
        XCTAssertEqual(config.mouse.gestureMappings.count, 2)
        XCTAssertNoThrow(try config.validate())
    }
}
