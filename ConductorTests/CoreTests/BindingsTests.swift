import XCTest
@testable import Conductor

@MainActor
final class BindingsTests: XCTestCase {

    private func key(_ name: String, _ mods: [String] = []) -> KeySpec {
        KeySpec(key: name, modifiers: mods)
    }

    private func roundTrip(_ config: ConductorConfig) throws -> ConductorConfig {
        try PreferencesStore.decode(JSONEncoder().encode(config))
    }

    private func isWindowAction(_ binding: InputBinding, _ action: WindowAction) -> Bool {
        if case .window(let found) = binding.action { return found == action }
        return false
    }

    // MARK: - Reading the module settings as bindings

    func testDefaultConfigYieldsTheDefaultWindowShortcuts() {
        let bindings = ConductorConfig().bindings
        let windowActions = bindings.compactMap { binding -> WindowAction? in
            if case .window(let action) = binding.action { return action }
            return nil
        }
        XCTAssertEqual(Set(windowActions), WindowShortcut.defaultActions)
        XCTAssertTrue(bindings.allSatisfy { $0.module == .windows })
    }

    func testBindingIdsAreUnique() {
        var config = ConductorConfig()
        config.windows.shortcuts = WindowShortcut.rectangleDefaults
        config.strip.shortcuts = StripShortcut.suggested
        config.general.pauseShortcut = key("p", ["ctrl", "cmd"])
        config.shelf.shortcut = key("s", ["ctrl", "option"])
        config.mouse.gestureMappings = [
            .preset(.spacesAndMissionControl, button: 3),
            .preset(.scrollAndNavigate, button: 4),
        ]
        let ids = config.bindings.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testSimpleAndAppSpecificRemaps() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        let global = SimpleRemap(id: "g", from: key("caps_lock"), to: key("escape"))
        let scoped = SimpleRemap(id: "s", from: key("a"), to: key("b"), enabled: false)
        config = config.editingActiveProfile {
            $0.simpleRemaps = [global]
            $0.appSpecific = [AppSpecificRules(appBundleId: "com.apple.Terminal", simpleRemaps: [scoped])]
        }
        let bindings = config.bindings
        XCTAssertEqual(bindings.count, 2)

        XCTAssertEqual(bindings[0].trigger, .key(key("caps_lock")))
        XCTAssertEqual(bindings[0].action, .remap(key("escape")))
        XCTAssertEqual(bindings[0].apps, [])
        XCTAssertEqual(bindings[0].module, .keyboard)

        XCTAssertFalse(bindings[1].enabled)
        XCTAssertEqual(bindings[1].apps, ["com.apple.Terminal"])
    }

    func testTapHoldIsOneBinding() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        let rule = ComplexModification(
            id: "cmd_tap_escape", description: "Left Cmd alone → Escape", type: .tapHold,
            from: key("left_cmd"), tap: key("escape"), hold: key("left_cmd"), tapThresholdMs: 250)
        config = config.editingActiveProfile { $0.complexModifications = [rule] }

        let bindings = config.bindings
        XCTAssertEqual(bindings.count, 1)
        XCTAssertEqual(bindings[0].trigger, .key(key("left_cmd")))
        XCTAssertEqual(bindings[0].action, .tapHold(tap: key("escape"), hold: key("left_cmd"), thresholdMs: 250))
        XCTAssertEqual(bindings[0].label, "Left Cmd alone → Escape")
        XCTAssertEqual(bindings[0].module, .keyboard)
    }

    func testSequenceRule() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        let rule = ComplexModification(
            id: "double_esc", description: "Esc Esc", type: .sequence,
            from: key("escape"), tap: key("f", ["ctrl"]),
            sequence: [key("escape"), key("escape")], sequenceWindowMs: 500)
        config = config.editingActiveProfile { $0.complexModifications = [rule] }

        let bindings = config.bindings
        XCTAssertEqual(bindings.count, 1)
        XCTAssertEqual(bindings[0].trigger, .sequence([key("escape"), key("escape")], windowMs: 500))
        XCTAssertEqual(bindings[0].action, .keystroke(key("f", ["ctrl"])))
    }

    func testPauseAndShelfShortcuts() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.general.pauseShortcut = key("p", ["ctrl", "option"])
        config.shelf.shortcut = key("s", ["ctrl", "option"])
        let bindings = config.bindings
        XCTAssertEqual(bindings.map(\.action), [.pause, .toggleShelf])
        XCTAssertEqual(bindings.map(\.module), [.general, .shelf])

        config.general.pauseShortcut = nil
        config.shelf.shortcut = nil
        XCTAssertTrue(config.bindings.isEmpty)
    }

    func testMouseGestureExpandsToOneBindingPerFilledSlot() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.mouse.gestureMappings = [.preset(.spacesAndMissionControl, button: 3)]
        let bindings = config.bindings
        // click, left, right, up and down are filled; hold is not.
        XCTAssertEqual(bindings.count, 5)
        XCTAssertTrue(bindings.allSatisfy { $0.module == .mouse })
        XCTAssertTrue(bindings.contains {
            $0.trigger == .gesture(.mouseButton(3), .left, dragThresholdPx: 24) && $0.action == .system(.previousSpace)
        })
    }

    func testLegacyButtonMappingsOnlyCountWithoutGestures() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.mouse.buttonMappings = [ButtonMapping(button: 4, action: .forward)]
        XCTAssertEqual(config.bindings.count, 1)
        XCTAssertEqual(config.bindings[0].action, .system(.forward))

        config.mouse.gestureMappings = [MouseGestureMapping(button: 3, clickAction: .back)]
        let bindings = config.bindings
        XCTAssertEqual(bindings.count, 1)
        XCTAssertEqual(bindings[0].action, .system(.back), "Gesture mappings replace the legacy list")
    }

    func testKeyboardTriggeredGesture() throws {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        let code = try XCTUnwrap(KeyCodes.code(for: "f13"))
        config.mouse.gestureMappings = [
            MouseGestureMapping(button: 0, triggerKeyCode: Int(code), triggerModifiers: ["ctrl"],
                                clickAction: .missionControl),
        ]
        let bindings = config.bindings
        XCTAssertEqual(bindings.count, 1)
        // A key that runs an action reads as a plain key trigger.
        XCTAssertEqual(bindings[0].trigger, .key(key("f13", ["ctrl"])))
        XCTAssertEqual(bindings[0].action, .system(.missionControl))
    }

    func testModuleSwitchGatesBindings() {
        var config = ConductorConfig()
        config.windows.enabled = false
        config.strip.enabled = true
        XCTAssertFalse(config.isEnabled(.windows))
        XCTAssertTrue(config.isEnabled(.strip))
        XCTAssertTrue(config.isEnabled(.general))
    }

    func testKeyComboOnlyForPlainKeyTriggers() {
        let plain = InputBinding(id: "a", trigger: .key(key("left", ["ctrl"])), action: .pause)
        XCTAssertEqual(plain.keyCombo, HotkeyParser.Combo(key: "left", modifiers: ["ctrl"]))
        let sequence = InputBinding(id: "b", trigger: .sequence([key("g")], windowMs: 500),
                                    action: .keystroke(key("escape")))
        XCTAssertNil(sequence.keyCombo)
    }

    // MARK: - Writing bindings back to the module settings

    private func richConfig() -> ConductorConfig {
        var config = ConductorConfig()
        config.strip.shortcuts = StripShortcut.suggested
        config.general.pauseShortcut = key("p", ["ctrl", "cmd"])
        config.shelf.shortcut = key("s", ["ctrl", "option"])
        config.mouse.gestureMappings = [
            .preset(.spacesAndMissionControl, button: 3),
            .preset(.scrollAndNavigate, button: 4),
        ]
        let tapHold = ComplexModification(
            id: "tap", description: "Cmd tap", type: .tapHold,
            from: key("left_cmd"), tap: key("escape"), hold: key("left_cmd"), tapThresholdMs: 220)
        let sequence = ComplexModification(
            id: "seq", description: "gg", type: .sequence,
            from: key("g"), tap: key("home"), sequence: [key("g"), key("g")], sequenceWindowMs: 600)
        return config.editingActiveProfile {
            $0.simpleRemaps = [SimpleRemap(id: "r1", from: key("caps_lock"), to: key("escape"))]
            $0.appSpecific = [AppSpecificRules(appBundleId: "com.apple.Terminal",
                                               simpleRemaps: [SimpleRemap(id: "r2", from: key("a"), to: key("b"))])]
            $0.complexModifications = [tapHold, sequence]
        }
    }

    func testAssigningTheBindingsBackChangesNothing() {
        var config = richConfig()
        let before = config.bindings
        config.bindings = before
        XCTAssertEqual(config.bindings, before)
        XCTAssertNoThrow(try config.validate())
    }

    func testBindingIdsDoNotGrowWhenReassigned() {
        var config = ConductorConfig()
        config = config.editingActiveProfile {
            $0.simpleRemaps = [SimpleRemap(id: "abc", from: key("a"), to: key("b"))]
        }
        let first = config.bindings[0].id
        XCTAssertEqual(first, "remap:abc")
        config.bindings = config.bindings
        config.bindings = config.bindings
        XCTAssertEqual(config.bindings[0].id, first)
        XCTAssertEqual(config.keyboard.profiles[0].simpleRemaps[0].id, "abc")
    }

    func testNewBindingsReachTheModulesThatRunThem() throws {
        var config = ConductorConfig()
        var list = config.bindings
        list.append(InputBinding(id: "n1", trigger: .key(key("f13", ["ctrl"])), action: .system(.missionControl)))
        list.append(InputBinding(id: "n2", trigger: .key(key("a")), action: .remap(key("b")),
                                 apps: ["com.apple.Terminal"]))
        list.append(InputBinding(id: "n3", trigger: .key(key("caps_lock")),
                                 action: .tapHold(tap: key("escape"), hold: key("left_ctrl"), thresholdMs: 200),
                                 label: "Caps"))
        config.bindings = list

        let code = try XCTUnwrap(KeyCodes.code(for: "f13"))
        XCTAssertEqual(config.mouse.gestureMappings.count, 1)
        XCTAssertEqual(config.mouse.gestureMappings[0].triggerKeyCode, Int(code))
        XCTAssertEqual(config.mouse.gestureMappings[0].clickAction, .missionControl)
        XCTAssertEqual(config.keyboard.profiles[0].appSpecific.map(\.appBundleId), ["com.apple.Terminal"])
        XCTAssertEqual(config.keyboard.profiles[0].complexModifications.map(\.description), ["Caps"])
        XCTAssertNoThrow(try config.validate())
    }

    func testSwitchedOffBindingsAreKeptButNotRun() throws {
        var config = ConductorConfig()
        var list = config.bindings
        let index = try XCTUnwrap(list.firstIndex { isWindowAction($0, .leftHalf) })
        list[index].enabled = false
        config.bindings = list

        XCTAssertFalse(config.windows.shortcuts.contains { $0.action == .leftHalf })
        let kept = try XCTUnwrap(config.bindings.first { isWindowAction($0, .leftHalf) })
        XCTAssertFalse(kept.enabled)

        let saved = try roundTrip(config)
        XCTAssertFalse(saved.windows.shortcuts.contains { $0.action == .leftHalf })
        XCTAssertEqual(saved.bindings.first { isWindowAction($0, .leftHalf) }?.enabled, false)

        var enabledAgain = saved.bindings
        let again = try XCTUnwrap(enabledAgain.firstIndex { isWindowAction($0, .leftHalf) })
        enabledAgain[again].enabled = true
        var restored = saved
        restored.bindings = enabledAgain
        XCTAssertTrue(restored.windows.shortcuts.contains { $0.action == .leftHalf })
    }

    func testBindingsNoModuleCanRunAreKeptSwitchedOff() {
        // Remapping only works on a key, so a mouse button cannot remap.
        var config = ConductorConfig()
        config.bindings = [
            InputBinding(id: "x", trigger: .gesture(.mouseButton(3), .click, dragThresholdPx: 24),
                         action: .remap(key("a"))),
        ]
        XCTAssertEqual(config.bindings.count, 1)
        XCTAssertFalse(config.bindings[0].enabled)
        XCTAssertTrue(config.mouse.gestureMappings.isEmpty)
    }

    // MARK: - Any trigger, any action

    func testAMouseGestureCanMoveAWindow() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        let gesture = InputBinding(id: "g", trigger: .gesture(.mouseButton(3), .left, dragThresholdPx: 30),
                                   action: .window(.leftHalf))
        config.bindings = [gesture]

        XCTAssertEqual(config.mouse.gestureMappings.count, 1)
        let mapping = config.mouse.gestureMappings[0]
        XCTAssertEqual(mapping.button, 3)
        XCTAssertEqual(mapping.resolvedAction(.left), .window(.leftHalf))
        XCTAssertNil(mapping.resolvedAction(.right))
        XCTAssertEqual(mapping.dragThresholdPx, 30)

        // And it reads back the same, switched on.
        XCTAssertEqual(config.bindings.count, 1)
        XCTAssertTrue(config.bindings[0].enabled)
        XCTAssertEqual(config.bindings[0].trigger, gesture.trigger)
        XCTAssertEqual(config.bindings[0].action, gesture.action)
    }

    func testOneButtonCanMixSystemAndOtherActions() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.bindings = [
            InputBinding(id: "a", trigger: .gesture(.mouseButton(4), .click, dragThresholdPx: 24),
                         action: .system(.missionControl)),
            InputBinding(id: "b", trigger: .gesture(.mouseButton(4), .up, dragThresholdPx: 24),
                         action: .strip(.toggleOverview)),
        ]
        XCTAssertEqual(config.mouse.gestureMappings.count, 1)
        let mapping = config.mouse.gestureMappings[0]
        XCTAssertEqual(mapping.clickAction, .missionControl)
        XCTAssertEqual(mapping.resolvedAction(.up), .strip(.toggleOverview))
        XCTAssertNoThrow(try config.validate())
    }

    func testAKeySequenceCanRunAnyAction() throws {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.bindings = [
            InputBinding(id: "s", trigger: .sequence([key("w"), key("m")], windowMs: 600),
                         action: .window(.maximize), label: "w m"),
        ]
        let rule = try XCTUnwrap(config.keyboard.profiles[0].complexModifications.first)
        XCTAssertEqual(rule.type, .sequence)
        XCTAssertEqual(rule.action, .window(.maximize))
        XCTAssertNil(rule.tap)
        XCTAssertNoThrow(try config.validate())

        let saved = try roundTrip(config)
        XCTAssertEqual(saved.bindings.first?.action, .window(.maximize))
    }

    func testAKeyCanPressAnotherKeyOrGrabText() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.bindings = [
            InputBinding(id: "k", trigger: .key(key("f13")), action: .keystroke(key("c", ["cmd"]))),
            InputBinding(id: "t", trigger: .key(key("f14")), action: .grabText),
        ]
        XCTAssertEqual(config.mouse.gestureMappings.count, 2)
        XCTAssertEqual(config.mouse.gestureMappings[0].resolvedAction(.click), .keystroke(key("c", ["cmd"])))
        XCTAssertEqual(config.mouse.gestureMappings[1].resolvedAction(.click), .grabText)
        XCTAssertEqual(config.bindings.map(\.action), [.keystroke(key("c", ["cmd"])), .grabText])
        XCTAssertTrue(config.bindings.allSatisfy(\.enabled))
    }

    func testASecondPauseKeyOrGestureSlotIsKeptSwitchedOff() {
        var config = ConductorConfig()
        config.windows.shortcuts = []
        config.bindings = [
            InputBinding(id: "p1", trigger: .key(key("p", ["ctrl", "option"])), action: .pause),
            InputBinding(id: "p2", trigger: .key(key("q", ["ctrl", "option"])), action: .pause),
            InputBinding(id: "g1", trigger: .gesture(.mouseButton(3), .left, dragThresholdPx: 24), action: .window(.leftHalf)),
            InputBinding(id: "g2", trigger: .gesture(.mouseButton(3), .left, dragThresholdPx: 24), action: .window(.maximize)),
        ]
        XCTAssertEqual(config.general.pauseShortcut, key("p", ["ctrl", "option"]))
        XCTAssertEqual(config.mouse.gestureMappings.first?.resolvedAction(.left), .window(.leftHalf))
        // Nothing is lost: the second ones are still in the list, switched off.
        XCTAssertEqual(config.bindings.count, 4)
        XCTAssertEqual(config.bindings.filter { !$0.enabled }.map(\.id).sorted(), ["g2", "p2"])
    }

    func testGrabTextSurvivesJSON() throws {
        let list = [InputBinding(id: "1", trigger: .key(key("t", ["ctrl"])), action: .grabText)]
        let data = try JSONEncoder().encode(list)
        XCTAssertEqual(try JSONDecoder().decode([InputBinding].self, from: data), list)
    }

    func testUnknownKeysInSwitchedOffBindingsFailValidation() {
        var config = ConductorConfig()
        config.bindings = [
            InputBinding(id: "x", enabled: false, trigger: .key(key("not_a_key")), action: .pause),
        ]
        XCTAssertThrowsError(try config.validate())
    }

    // MARK: - File format

    func testEveryTriggerAndActionSurvivesJSON() throws {
        let list: [InputBinding] = [
            InputBinding(id: "1", trigger: .key(key("a", ["cmd"])), action: .remap(key("b"))),
            InputBinding(id: "2", enabled: false,
                         trigger: .sequence([key("g"), key("g")], windowMs: 500),
                         action: .keystroke(key("escape")), label: "gg"),
            InputBinding(id: "3", trigger: .key(key("caps_lock")),
                         action: .tapHold(tap: key("escape"), hold: key("left_ctrl"), thresholdMs: 250)),
            InputBinding(id: "4", trigger: .gesture(.mouseButton(3), .left, dragThresholdPx: 30),
                         action: .system(.previousSpace)),
            InputBinding(id: "5", trigger: .gesture(.key(key("f13", ["ctrl"])), .click, dragThresholdPx: 24),
                         action: .system(.missionControl)),
            InputBinding(id: "6", trigger: .key(key("left", ["ctrl", "option"])), action: .window(.leftHalf),
                         apps: ["com.apple.*"]),
            InputBinding(id: "7", trigger: .key(key("left", ["ctrl", "cmd"])), action: .strip(.focusLeft)),
            InputBinding(id: "8", trigger: .key(key("p", ["ctrl"])), action: .pause),
            InputBinding(id: "9", trigger: .key(key("s", ["ctrl"])), action: .toggleShelf),
        ]
        let data = try JSONEncoder().encode(list)
        XCTAssertEqual(try JSONDecoder().decode([InputBinding].self, from: data), list)
    }

    func testBindingJSONUsesReadableNames() throws {
        let binding = InputBinding(id: "1", trigger: .key(key("caps_lock")), action: .remap(key("escape")))
        let data = try JSONEncoder().encode([binding])
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let trigger = try XCTUnwrap(objects[0]["trigger"] as? [String: Any])
        let action = try XCTUnwrap(objects[0]["action"] as? [String: Any])
        XCTAssertEqual(trigger["type"] as? String, "key")
        XCTAssertEqual(trigger["key"] as? String, "caps_lock")
        XCTAssertEqual(action["type"] as? String, "remap")
        XCTAssertEqual(action["key"] as? String, "escape")
    }

    func testUnknownBindingTypesAreRejected() {
        let json = #"[{"id":"x","trigger":{"type":"bogus"},"action":{"type":"pause"}}]"#
        XCTAssertThrowsError(try JSONDecoder().decode([InputBinding].self, from: Data(json.utf8)))
    }

    func testHandWrittenBindingsInAVersionSixFile() throws {
        let encoded = try JSONEncoder().encode(ConductorConfig())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let windowTrigger: [String: Any] = ["type": "key", "key": "left", "modifiers": ["ctrl", "option"]]
        let windowAction: [String: Any] = ["type": "window", "action": "left_half"]
        let remapTrigger: [String: Any] = ["type": "key", "key": "caps_lock"]
        let remapAction: [String: Any] = ["type": "remap", "key": "escape"]
        let bindings: [[String: Any]] = [
            ["id": "w1", "trigger": windowTrigger, "action": windowAction],
            ["id": "r1", "trigger": remapTrigger, "action": remapAction],
        ]
        object["bindings"] = bindings
        let config = try PreferencesStore.decode(JSONSerialization.data(withJSONObject: object))

        XCTAssertEqual(config.version, 6)
        XCTAssertEqual(config.windows.shortcuts.map(\.action), [.leftHalf])
        XCTAssertEqual(config.keyboard.profiles[0].simpleRemaps.count, 1)
        XCTAssertEqual(config.bindings.count, 2)
    }

    func testAnEmptyBindingsListClearsEveryShortcut() throws {
        let encoded = try JSONEncoder().encode(ConductorConfig())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["bindings"] = [[String: Any]]()
        let config = try PreferencesStore.decode(JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(config.windows.shortcuts.isEmpty)
        XCTAssertTrue(config.bindings.isEmpty)
    }

    func testRichConfigSurvivesSaving() throws {
        let config = richConfig()
        let saved = try roundTrip(config)
        XCTAssertEqual(saved.bindings, config.bindings)
    }
}
