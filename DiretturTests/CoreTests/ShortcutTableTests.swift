import XCTest
import CoreGraphics
@testable import Direttur

final class ShortcutTableTests: XCTestCase {

    private func key(_ name: String, _ mods: [String] = []) -> KeySpec { KeySpec(key: name, modifiers: mods) }

    private func binding(_ id: String, _ spec: KeySpec, _ action: BindingAction,
                         enabled: Bool = true, apps: [String] = []) -> InputBinding {
        InputBinding(id: id, enabled: enabled, trigger: .key(spec), action: action, apps: apps)
    }

    private func combo(_ name: String, _ mods: [String] = []) -> HotkeyParser.Combo {
        HotkeyParser.Combo(key: name, modifiers: mods)!
    }

    private func compile(_ bindings: [InputBinding], off: Set<BindingModule> = []) -> ShortcutTable {
        ShortcutTable.compile(bindings: bindings, isEnabled: { !off.contains($0) })
    }

    // MARK: - Compiling

    func testCompilesEveryKindOfPlainKeyShortcut() {
        let table = compile([
            binding("w", key("left", ["ctrl", "option"]), .window(.leftHalf)),
            binding("s", key("h", ["ctrl", "cmd"]), .strip(.focusLeft)),
            binding("sys", key("1", ["ctrl"]), .system(.missionControl)),
            binding("ks", key("2", ["ctrl"]), .keystroke(key("c", ["cmd"]))),
            binding("shelf", key("s", ["ctrl", "option"]), .toggleShelf),
            binding("grab", key("g", ["ctrl", "option"]), .grabText),
        ])
        XCTAssertEqual(table.entries.count, 6)
        XCTAssertEqual(table.entries[combo("left", ["ctrl", "option"])]?.action, .window(.leftHalf))
        XCTAssertEqual(table.entries[combo("h", ["ctrl", "cmd"])]?.action, .strip(.focusLeft))
        XCTAssertEqual(table.entries[combo("1", ["ctrl"])]?.action, .system(.missionControl))
        XCTAssertEqual(table.entries[combo("2", ["ctrl"])]?.action, .keystroke(key("c", ["cmd"])))
        XCTAssertEqual(table.entries[combo("s", ["ctrl", "option"])]?.action, .toggleShelf)
        XCTAssertEqual(table.entries[combo("g", ["ctrl", "option"])]?.action, .grabText)
        XCTAssertTrue(table.conflicts.isEmpty)
    }

    func testPauseGoesToPauseCombosNotEntries() {
        let table = compile([binding("pause", key("p", ["ctrl", "option", "cmd"]), .pause)])
        XCTAssertEqual(table.pauseCombos, [combo("p", ["ctrl", "option", "cmd"])])
        XCTAssertTrue(table.entries.isEmpty)
    }

    func testKeyboardRewritingAndNonKeyTriggersAreNotInTheTable() {
        let table = compile([
            binding("remap", key("a"), .remap(key("b"))),
            binding("taphold", key("caps_lock"), .tapHold(tap: key("escape"), hold: key("left_ctrl"), thresholdMs: 200)),
            InputBinding(id: "seq", trigger: .sequence([key("a"), key("b")], windowMs: 500), action: .window(.maximize)),
            InputBinding(id: "mouse", trigger: .gesture(.mouseButton(3), .click, dragThresholdPx: 24), action: .system(.back)),
        ])
        XCTAssertTrue(table.entries.isEmpty)
        XCTAssertTrue(table.pauseCombos.isEmpty)
    }

    func testDisabledBindingsAndSwitchedOffModulesAreLeftOut() {
        let list = [
            binding("off", key("left", ["ctrl"]), .window(.leftHalf), enabled: false),
            binding("win", key("right", ["ctrl"]), .window(.rightHalf)),
            binding("strip", key("h", ["ctrl"]), .strip(.focusLeft)),
            binding("sys", key("1", ["ctrl"]), .system(.missionControl)),
            binding("ks", key("2", ["ctrl"]), .keystroke(key("c", ["cmd"]))),
            binding("grab", key("g", ["ctrl"]), .grabText),
            binding("shelf", key("s", ["ctrl"]), .toggleShelf),
            binding("pause", key("p", ["ctrl"]), .pause),
        ]
        XCTAssertNil(compile(list).entries[combo("left", ["ctrl"])])
        XCTAssertEqual(compile(list).entries.count, 6)

        XCTAssertNil(compile(list, off: [.windows]).entries[combo("right", ["ctrl"])])
        XCTAssertNil(compile(list, off: [.strip]).entries[combo("h", ["ctrl"])])
        XCTAssertNil(compile(list, off: [.shelf]).entries[combo("s", ["ctrl"])])
        // Key-triggered system actions, key presses and Grab Text follow the mouse module's switch.
        let noMouse = compile(list, off: [.mouse])
        XCTAssertNil(noMouse.entries[combo("1", ["ctrl"])])
        XCTAssertNil(noMouse.entries[combo("2", ["ctrl"])])
        XCTAssertNil(noMouse.entries[combo("g", ["ctrl"])])
        XCTAssertEqual(noMouse.entries.count, 3)
        // Keyboard being off does not touch them; the pause shortcut never depends on a module.
        XCTAssertEqual(compile(list, off: [.keyboard]).entries.count, 6)
        XCTAssertEqual(compile(list, off: [.windows, .strip, .shelf, .mouse, .keyboard]).pauseCombos.count, 1)
    }

    func testUnknownKeysAreSkipped() {
        let table = compile([binding("bad", key("not_a_key", ["ctrl"]), .window(.leftHalf))])
        XCTAssertTrue(table.entries.isEmpty)
    }

    func testCompilesFromTheConfigAndFollowsModuleSwitches() {
        var config = DiretturConfig()
        config.windows.shortcuts = [WindowShortcut(action: .leftHalf, key: "left", modifiers: ["ctrl", "option"])]
        config.strip.shortcuts = [StripShortcut(action: .focusRight, key: "l", modifiers: ["ctrl", "cmd"])]
        config.general.pauseShortcut = key("p", ["ctrl", "option", "cmd"])
        config.shelf.shortcut = key("s", ["ctrl", "option"])
        config.windows.enabled = true
        config.strip.enabled = true
        config.shelf.enabled = true

        let table = ShortcutTable.compile(config: config)
        XCTAssertEqual(table.entries[combo("left", ["ctrl", "option"])]?.action, .window(.leftHalf))
        XCTAssertEqual(table.entries[combo("l", ["ctrl", "cmd"])]?.action, .strip(.focusRight))
        XCTAssertEqual(table.entries[combo("s", ["ctrl", "option"])]?.action, .toggleShelf)
        XCTAssertEqual(table.pauseCombos, [combo("p", ["ctrl", "option", "cmd"])])

        config.windows.enabled = false
        XCTAssertNil(ShortcutTable.compile(config: config).entries[combo("left", ["ctrl", "option"])])
    }

    func testKeyTriggeredSystemActionsKeptAsGesturesStillCompile() {
        // A key that runs a system action is stored as a keyboard-triggered gesture in the mouse settings.
        var config = DiretturConfig()
        config.windows.shortcuts = []
        config.mouse.enabled = true
        let code = Int(KeyCodes.code(for: "quote")!)
        config.mouse.gestureMappings = [
            MouseGestureMapping(button: 0, triggerKeyCode: code, triggerModifiers: ["ctrl"], clickAction: .missionControl)
        ]
        let table = ShortcutTable.compile(config: config)
        XCTAssertEqual(table.entries[combo("quote", ["ctrl"])]?.action, .system(.missionControl))
        config.mouse.enabled = false
        XCTAssertTrue(ShortcutTable.compile(config: config).entries.isEmpty)
    }

    // MARK: - Modifier normalisation

    func testLiveEventsWithDeviceBitsMatchTheCompiledCombo() throws {
        let table = compile([binding("w", key("left", ["cmd", "ctrl"]), .window(.leftHalf))])
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: "left")!, keyDown: true))
        // fn, non-coalesced and a device-dependent bit ride along on real arrow-key events.
        event.flags = [.maskCommand, .maskControl, .maskSecondaryFn, .maskNonCoalesced, CGEventFlags(rawValue: 0x20)]
        XCTAssertNotNil(table.entries[HotkeyParser.Combo(event: event)])
        event.flags = [.maskCommand]
        XCTAssertNil(table.entries[HotkeyParser.Combo(event: event)])
    }

    func testModifierOrderAndSpellingDoNotMatter() {
        let a = compile([binding("a", key("left", ["ctrl", "option", "cmd"]), .window(.leftHalf))])
        let b = compile([binding("a", key("left", ["command", "alt", "control"]), .window(.leftHalf))])
        XCTAssertEqual(a, b)
    }

    // MARK: - Apps filter

    func testAppsFilterKeepsTheListAndMatchesWildcards() {
        let table = compile([binding("w", key("left", ["ctrl"]), .window(.leftHalf),
                                     apps: ["com.apple.Terminal", "com.example.*"])])
        let entry = try! XCTUnwrap(table.entries[combo("left", ["ctrl"])])
        XCTAssertEqual(entry.apps, ["com.apple.Terminal", "com.example.*"])
        XCTAssertTrue(entry.applies(toApp: "com.apple.Terminal"))
        XCTAssertTrue(entry.applies(toApp: "com.example.Editor"))
        XCTAssertFalse(entry.applies(toApp: "com.apple.finder"))
        XCTAssertFalse(entry.applies(toApp: nil))
    }

    func testNoAppsMeansEverywhere() {
        let table = compile([binding("w", key("left", ["ctrl"]), .window(.leftHalf))])
        let entry = try! XCTUnwrap(table.entries[combo("left", ["ctrl"])])
        XCTAssertTrue(entry.applies(toApp: "com.apple.finder"))
        XCTAssertTrue(entry.applies(toApp: nil))
    }

    // MARK: - Repeat policy

    func testOnlyStepwiseActionsRepeatWhenHeld() {
        for action in WindowAction.allCases {
            XCTAssertEqual(ShortcutTable.repeatPolicy(for: .window(action)),
                           action.repeatsWhenHeld ? .whileHeld : .once, "\(action)")
        }
        for action in StripAction.allCases {
            XCTAssertEqual(ShortcutTable.repeatPolicy(for: .strip(action)),
                           action.repeatsWhenHeld ? .whileHeld : .once, "\(action)")
        }
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .window(.makeLarger)), .whileHeld)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .window(.leftHalf)), .once)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .strip(.focusLeft)), .whileHeld)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .strip(.togglePin)), .once)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .system(.missionControl)), .once)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .keystroke(key("c", ["cmd"]))), .once)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .toggleShelf), .once)
        XCTAssertEqual(ShortcutTable.repeatPolicy(for: .grabText), .once)
    }

    func testEntriesCarryTheirRepeatPolicy() {
        let table = compile([
            binding("grow", key("equal_sign", ["ctrl"]), .window(.makeLarger)),
            binding("half", key("left", ["ctrl"]), .window(.leftHalf)),
        ])
        XCTAssertEqual(table.entries[combo("equal_sign", ["ctrl"])]?.repeatPolicy, .whileHeld)
        XCTAssertEqual(table.entries[combo("left", ["ctrl"])]?.repeatPolicy, .once)
    }

    // MARK: - Conflicts

    func testFirstBindingKeepsTheComboAndTheOtherIsReported() {
        let table = compile([
            binding("first", key("left", ["ctrl"]), .window(.leftHalf)),
            binding("second", key("left", ["ctrl"]), .window(.rightHalf)),
        ])
        XCTAssertEqual(table.entries[combo("left", ["ctrl"])]?.bindingID, "first")
        XCTAssertEqual(table.conflicts.count, 1)
        XCTAssertEqual(table.conflicts.first?.keptBindingID, "first")
        XCTAssertEqual(table.conflicts.first?.droppedBindingID, "second")
        XCTAssertFalse(table.conflicts[0].message.isEmpty)
    }

    func testDisabledBindingsDoNotCauseConflicts() {
        let table = compile([
            binding("off", key("left", ["ctrl"]), .window(.leftHalf), enabled: false),
            binding("on", key("left", ["ctrl"]), .window(.rightHalf)),
        ])
        XCTAssertEqual(table.entries[combo("left", ["ctrl"])]?.bindingID, "on")
        XCTAssertTrue(table.conflicts.isEmpty)
    }

    func testPriorityFollowsTheOldModuleOrder() {
        // Key-triggered system actions (mouse module) beat window shortcuts, then strip, then the shelf,
        // whatever order the list is in.
        let k = key("j", ["ctrl"])
        let table = compile([
            binding("shelf", k, .toggleShelf),
            binding("strip", k, .strip(.focusLeft)),
            binding("window", k, .window(.leftHalf)),
            binding("system", k, .system(.missionControl)),
        ])
        XCTAssertEqual(table.entries[combo("j", ["ctrl"])]?.bindingID, "system")
        XCTAssertEqual(table.conflicts.map(\.droppedBindingID), ["window", "strip", "shelf"])

        let noMouse = compile([
            binding("shelf", k, .toggleShelf),
            binding("strip", k, .strip(.focusLeft)),
            binding("window", k, .window(.leftHalf)),
        ])
        XCTAssertEqual(noMouse.entries[combo("j", ["ctrl"])]?.bindingID, "window")
    }

    func testThePauseComboWinsOverEverythingElse() {
        let k = key("p", ["ctrl", "option", "cmd"])
        let table = compile([
            binding("window", k, .window(.leftHalf)),
            binding("pause", k, .pause),
        ])
        XCTAssertTrue(table.entries.isEmpty)
        XCTAssertEqual(table.pauseCombos, [combo("p", ["ctrl", "option", "cmd"])])
        XCTAssertEqual(table.conflicts.first?.keptBindingID, "pause")
        XCTAssertEqual(table.conflicts.first?.droppedBindingID, "window")
    }

    // MARK: - Equality (used to skip needless swaps)

    func testIdenticalConfigsGiveEqualTables() {
        let config = DiretturConfig()
        XCTAssertEqual(ShortcutTable.compile(config: config), ShortcutTable.compile(config: config))
        var other = config
        other.windows.shortcuts = []
        XCTAssertNotEqual(ShortcutTable.compile(config: config), ShortcutTable.compile(config: other))
    }
}

// MARK: - Router

final class ShortcutRouterTests: XCTestCase {

    private let proxy = CGEventTapProxy(bitPattern: 1)!

    private func event(_ name: String, down: Bool, flags: CGEventFlags = [], repeats: Bool = false) -> CGEvent {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: KeyCodes.code(for: name)!, keyDown: down)!
        e.flags = flags
        if repeats { e.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        return e
    }

    private func table(_ bindings: [InputBinding]) -> ShortcutTable {
        ShortcutTable.compile(bindings: bindings, isEnabled: { _ in true })
    }

    private func binding(_ id: String, _ name: String, _ mods: [String], _ action: BindingAction,
                         apps: [String] = []) -> InputBinding {
        InputBinding(id: id, trigger: .key(KeySpec(key: name, modifiers: mods)), action: action, apps: apps)
    }

    private final class Recorder {
        var actions: [BindingAction] = []
    }

    private func router(_ table: ShortcutTable, recorder: Recorder, front: String? = nil) -> ShortcutRouter {
        ShortcutRouter(table: table, run: { recorder.actions.append($0) }, frontmostApp: { front })
    }

    private func passes(_ router: ShortcutRouter, _ type: CGEventType, _ e: CGEvent) -> Bool {
        router.handle(proxy: proxy, type: type, event: e) != nil
    }

    func testSwallowsKeyDownAndKeyUpAndRunsTheActionOnce() {
        let rec = Recorder()
        let r = router(table([binding("w", "left", ["ctrl"], .window(.leftHalf))]), recorder: rec)
        XCTAssertFalse(passes(r, .keyDown, event("left", down: true, flags: .maskControl)))
        XCTAssertEqual(rec.actions, [.window(.leftHalf)])
        // Releasing the modifier first must not leak the key-up.
        XCTAssertFalse(passes(r, .keyUp, event("left", down: false)))
        XCTAssertTrue(passes(r, .keyUp, event("left", down: false)), "Only the matching key-up is swallowed")
    }

    func testOtherKeysAndOtherEventsPassThrough() {
        let rec = Recorder()
        let r = router(table([binding("w", "left", ["ctrl"], .window(.leftHalf))]), recorder: rec)
        XCTAssertTrue(passes(r, .keyDown, event("left", down: true)))
        XCTAssertTrue(passes(r, .keyDown, event("a", down: true, flags: .maskControl)))
        XCTAssertTrue(passes(r, .keyUp, event("a", down: false)))
        XCTAssertTrue(passes(r, .flagsChanged, event("left", down: true, flags: .maskControl)))
        XCTAssertTrue(rec.actions.isEmpty)
    }

    func testRepeatsAreSwallowedUnlessThePolicyRepeats() {
        let rec = Recorder()
        let r = router(table([
            binding("half", "left", ["ctrl"], .window(.leftHalf)),
            binding("grow", "equal_sign", ["ctrl"], .window(.makeLarger)),
        ]), recorder: rec)
        _ = r.handle(proxy: proxy, type: .keyDown, event: event("left", down: true, flags: .maskControl))
        XCTAssertFalse(passes(r, .keyDown, event("left", down: true, flags: .maskControl, repeats: true)))
        XCTAssertEqual(rec.actions, [.window(.leftHalf)], "A held half does not run again")

        rec.actions = []
        _ = r.handle(proxy: proxy, type: .keyDown, event: event("equal_sign", down: true, flags: .maskControl))
        XCTAssertFalse(passes(r, .keyDown, event("equal_sign", down: true, flags: .maskControl, repeats: true)))
        XCTAssertEqual(rec.actions, [.window(.makeLarger), .window(.makeLarger)])
    }

    func testAppsFilterPassesTheKeyThroughInOtherApps() {
        let rec = Recorder()
        let list = [binding("w", "left", ["ctrl"], .window(.leftHalf), apps: ["com.apple.Terminal"])]
        let elsewhere = router(table(list), recorder: rec, front: "com.apple.finder")
        XCTAssertTrue(passes(elsewhere, .keyDown, event("left", down: true, flags: .maskControl)))
        XCTAssertTrue(passes(elsewhere, .keyUp, event("left", down: false)))
        XCTAssertTrue(rec.actions.isEmpty)

        let inTerminal = router(table(list), recorder: rec, front: "com.apple.Terminal")
        XCTAssertFalse(passes(inTerminal, .keyDown, event("left", down: true, flags: .maskControl)))
        XCTAssertEqual(rec.actions, [.window(.leftHalf)])
    }

    func testUpdateSwapsTheWholeTable() {
        let rec = Recorder()
        let r = router(table([binding("w", "left", ["ctrl"], .window(.leftHalf))]), recorder: rec)
        r.update(table: table([binding("s", "right", ["ctrl"], .strip(.focusRight))]))
        XCTAssertTrue(passes(r, .keyDown, event("left", down: true, flags: .maskControl)))
        XCTAssertFalse(passes(r, .keyDown, event("right", down: true, flags: .maskControl)))
        XCTAssertEqual(rec.actions, [.strip(.focusRight)])
        r.update(table: .empty)
        XCTAssertTrue(passes(r, .keyDown, event("right", down: true, flags: .maskControl)))
    }

    func testSuspendingForgetsSwallowedKeys() {
        let rec = Recorder()
        let r = router(table([binding("w", "left", ["ctrl"], .window(.leftHalf))]), recorder: rec)
        _ = r.handle(proxy: proxy, type: .keyDown, event: event("left", down: true, flags: .maskControl))
        r.inputSuspended()
        XCTAssertTrue(passes(r, .keyUp, event("left", down: false)))
    }

    func testThePauseShortcutIsNotRunByTheRouter() {
        let rec = Recorder()
        let r = router(table([binding("pause", "p", ["ctrl"], .pause)]), recorder: rec)
        XCTAssertTrue(passes(r, .keyDown, event("p", down: true, flags: .maskControl)))
        XCTAssertTrue(rec.actions.isEmpty)
    }
}
