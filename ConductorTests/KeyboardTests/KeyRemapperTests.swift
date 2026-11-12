import XCTest
import CoreGraphics
@testable import Conductor

final class KeyRemapperTests: XCTestCase {

    override func tearDown() {
        KeyboardCleaningMode.shared.stop()
        super.tearDown()
    }

    func testSimpleKeySubstitution() {
        let remapper = KeyRemapper()
        let remap = SimpleRemap(
            from: KeySpec(key: "caps_lock", modifiers: []),
            to:   KeySpec(key: "escape",    modifiers: [])
        )
        remapper.update(remaps: [remap])

        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 57, keyDown: true) else {
            XCTFail("Could not create CGEvent")
            return
        }
        let result = remapper.apply(event: event)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.getIntegerValueField(.keyboardEventKeycode), Int64(KeyCodes.code(for: "escape")!))
    }

    func testNoMatchPassesThrough() {
        let remapper = KeyRemapper()
        let remap = SimpleRemap(
            from: KeySpec(key: "a", modifiers: []),
            to:   KeySpec(key: "b", modifiers: [])
        )
        remapper.update(remaps: [remap])

        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 1 /* s */, keyDown: true) else {
            XCTFail(); return
        }
        let result = remapper.apply(event: event)
        XCTAssertNil(result, "Non-matching key should return nil (no substitution)")
    }

    func testModifierPreservation() {
        let remapper = KeyRemapper()
        let remap = SimpleRemap(
            from: KeySpec(key: "a", modifiers: ["shift"]),
            to:   KeySpec(key: "b", modifiers: [])
        )
        remapper.update(remaps: [remap])

        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0 /* a */, keyDown: true) else {
            XCTFail(); return
        }
        event.flags = .maskShift

        let result = remapper.apply(event: event)
        XCTAssertNotNil(result)
        // Output should be 'b' with no shift
        XCTAssertFalse(result!.flags.contains(.maskShift))
    }

    func testKarabinerImporterImportsPointingButtonsAsKeyboardTriggeredMouseMappings() throws {
        let json = """
        {
          "profiles": [{
            "complex_modifications": {
              "rules": [{
                "manipulators": [
                  {
                    "type": "basic",
                    "from": {
                      "key_code": "quote",
                      "modifiers": { "mandatory": ["left_command"] }
                    },
                    "to": [{ "pointing_button": "button4" }]
                  },
                  {
                    "type": "basic",
                    "from": {
                      "key_code": "semicolon",
                      "modifiers": { "mandatory": ["left_command"] }
                    },
                    "to": [{ "pointing_button": "button5" }]
                  }
                ]
              }]
            }
          }]
        }
        """
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var config = ConductorConfig()
        let warnings = KarabinerImporter.run(from: url, into: &config)
        XCTAssertTrue(warnings.isEmpty)

        let mappings = config.mouse.gestureMappings
        XCTAssertEqual(mappings.count, 2)

        let button4 = try XCTUnwrap(mappings.first { $0.button == 4 })
        XCTAssertEqual(button4.triggerKeyCode, Int(KeyCodes.code(for: "quote")!))
        XCTAssertEqual(button4.triggerModifiers, ["cmd"])
        XCTAssertEqual(button4.clickAction, .back)

        let button5 = try XCTUnwrap(mappings.first { $0.button == 5 })
        XCTAssertEqual(button5.triggerKeyCode, Int(KeyCodes.code(for: "semicolon")!))
        XCTAssertEqual(button5.triggerModifiers, ["cmd"])
        XCTAssertEqual(button5.clickAction, .forward)
    }

    func testKeyboardCleaningModeSuppressesKeyboardEventsOnly() {
        KeyboardCleaningMode.shared.start(duration: 30)

        guard let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: "a")!, keyDown: true),
              let mouseEvent = CGEvent(
                mouseEventSource: nil,
                mouseType: .leftMouseDown,
                mouseCursorPosition: .zero,
                mouseButton: .left
              ) else {
            XCTFail("Could not create CGEvents")
            return
        }

        XCTAssertTrue(KeyboardCleaningMode.shared.shouldSuppress(type: .keyDown, event: keyEvent))
        XCTAssertFalse(KeyboardCleaningMode.shared.shouldSuppress(type: .leftMouseDown, event: mouseEvent))
    }

    func testKeyboardCleaningModeEmergencyChordUnlocks() {
        KeyboardCleaningMode.shared.start(duration: 30)

        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: "escape")!, keyDown: true) else {
            XCTFail("Could not create CGEvent")
            return
        }
        event.flags = [.maskControl, .maskAlternate, .maskCommand]

        XCTAssertFalse(KeyboardCleaningMode.shared.shouldSuppress(type: .keyDown, event: event))
        XCTAssertFalse(KeyboardCleaningMode.shared.shouldSuppress(type: .keyDown, event: event))
    }

    // MARK: - Caps Lock

    func testCapsLockRulesAreRewrittenToTheF18Key() {
        let caps = KeySpec(key: "caps_lock", modifiers: [])
        let escape = KeySpec(key: "escape", modifiers: [])
        let remaps = CapsLockMapping.proxied([SimpleRemap(from: caps, to: escape),
                                              SimpleRemap(from: KeySpec(key: "a", modifiers: []), to: escape)])
        XCTAssertEqual(remaps.map(\.from.key), ["f18", "a"])

        let rule = ComplexModification(id: "caps_tap", description: "", type: .tapHold, from: caps,
                                       tap: escape, hold: KeySpec(key: "left_ctrl", modifiers: []))
        XCTAssertEqual(CapsLockMapping.proxied([rule]).first?.from.key, "f18")
    }

    func testCapsLockWithAModifierIsLeftAlone() {
        let spec = KeySpec(key: "caps_lock", modifiers: ["shift"])
        XCTAssertFalse(CapsLockMapping.isCapsLock(spec))
        XCTAssertEqual(CapsLockMapping.proxied(spec), spec)
    }

    func testTheCapsLockMappingIsOnlyNeededByEnabledRules() {
        var profile = KeyboardProfile()
        XCTAssertFalse(CapsLockMapping.needed(in: profile))
        var remap = SimpleRemap(from: KeySpec(key: "caps_lock", modifiers: []), to: KeySpec(key: "escape", modifiers: []))
        profile.simpleRemaps = [remap]
        XCTAssertTrue(CapsLockMapping.needed(in: profile))
        remap.enabled = false
        profile.simpleRemaps = [remap]
        XCTAssertFalse(CapsLockMapping.needed(in: profile))
    }

    func testTheF18KeyHasTheCodeTheRemapperMatches() {
        XCTAssertEqual(KeyCodes.code(for: CapsLockMapping.proxyKeyName), 79)
    }
}
