import XCTest
import CoreGraphics
import ServiceManagement
import ApplicationServices
@testable import Conductor

/// Regression tests for flag normalization and stuck-key fixes.
final class ComboAndRemapRegressionTests: XCTestCase {

    // MARK: - Combo normalization

    /// Live events carry device-dependent flag bits (NX_DEVICE*KEYMASK, non-coalesced…).
    /// A Combo built from such an event must compare equal — and hash equal — to a
    /// Combo built from clean config values, or dictionary lookups fail.
    func testComboNormalizesDeviceDependentFlagBits() {
        let configCombo = HotkeyParser.Combo(key: "f", modifiers: ["cmd"])!

        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: configCombo.keyCode, keyDown: true) else {
            XCTFail(); return
        }
        // Simulate a real event: command plus a left-device bit and non-coalesced bit.
        event.flags = [.maskCommand, .maskNonCoalesced, CGEventFlags(rawValue: 0x8)]

        let eventCombo = HotkeyParser.Combo(event: event)
        XCTAssertEqual(eventCombo, configCombo)
        XCTAssertEqual(eventCombo.hashValue, configCombo.hashValue)
        XCTAssertTrue(configCombo.matches(event: event))

        // And as a dictionary key:
        let dict = [configCombo: "hit"]
        XCTAssertEqual(dict[eventCombo], "hit")
    }

    func testComboIgnoresImplicitFnOnArrowKeys() {
        // macOS sets the fn flag implicitly on arrow keys; combos must still match.
        let configCombo = HotkeyParser.Combo(key: "left", modifiers: ["ctrl", "option"])!
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: configCombo.keyCode, keyDown: true) else {
            XCTFail(); return
        }
        event.flags = [.maskControl, .maskAlternate, .maskSecondaryFn, .maskNumericPad]
        XCTAssertTrue(configCombo.matches(event: event))
    }

    // MARK: - KeyRemapper stuck-key regression

    /// Chorded remap (shift+a → b): if the user releases shift BEFORE releasing the key,
    /// the key-up must still be remapped to b, otherwise the app receives b-down / a-up
    /// and 'b' is left stuck down.
    func testKeyUpRemappedEvenAfterModifierReleased() {
        let remapper = KeyRemapper()
        remapper.update(remaps: [
            SimpleRemap(from: KeySpec(key: "a", modifiers: ["shift"]),
                        to:   KeySpec(key: "b", modifiers: []))
        ])

        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let up   = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
            XCTFail(); return
        }
        down.flags = .maskShift
        up.flags = []  // shift already released

        XCTAssertNotNil(remapper.apply(event: down))
        let upResult = remapper.apply(event: up)
        XCTAssertNotNil(upResult, "Key-up of a remapped down-key must also be remapped")
        XCTAssertEqual(
            upResult?.getIntegerValueField(.keyboardEventKeycode),
            Int64(KeyCodes.code(for: "b")!)
        )

        // A subsequent plain key-up with no preceding remapped down passes through.
        guard let up2 = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
            XCTFail(); return
        }
        up2.flags = []
        XCTAssertNil(remapper.apply(event: up2))
    }

    // MARK: - WindowHistory eviction

    func testWindowHistoryEvictsLeastRecentlyUsedWindows() {
        let history = WindowHistory(maxDepth: 5, maxWindows: 2)
        history.push(windowId: "w1", frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        history.push(windowId: "w2", frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        history.push(windowId: "w3", frame: CGRect(x: 0, y: 0, width: 3, height: 3))

        XCTAssertNil(history.pop(windowId: "w1"), "Oldest window should have been evicted")
        XCTAssertNotNil(history.pop(windowId: "w2"))
        XCTAssertNotNil(history.pop(windowId: "w3"))
    }
}

@MainActor
final class ConfigurationRecoveryTests: XCTestCase {
    private func temporaryConfig() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("config.json")
    }

    func testMalformedFileCannotBeOverwrittenBySettingsChanges() throws {
        let url = try temporaryConfig()
        let store = PreferencesStore(configURL: url)
        let invalid = Data("{ malformed".utf8)
        try invalid.write(to: url)
        store.config.general.launchAtLogin.toggle()
        XCTAssertFalse(store.save())
        XCTAssertEqual(try Data(contentsOf: url), invalid)
        XCTAssertNotNil(store.errorMessage)
    }

    func testRestorePreservesMalformedOriginalAndLoadsBackup() throws {
        let url = try temporaryConfig()
        let store = PreferencesStore(configURL: url)
        let expectedProfile = store.config.keyboard.activeProfile
        let invalid = Data("{ malformed".utf8)
        try invalid.write(to: url)
        store.restoreBackup()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.config.keyboard.activeProfile, expectedProfile)
        XCTAssertNoThrow(try PreferencesStore.decode(Data(contentsOf: url)))
        let files = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let preserved = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("config-before-restore-") })
        XCTAssertEqual(try Data(contentsOf: preserved), invalid)
    }

    func testInvalidReloadKeepsCurrentSettings() throws {
        let url = try temporaryConfig()
        let store = PreferencesStore(configURL: url)
        store.config.keyboard.profiles[0].name = "Current settings"
        XCTAssertTrue(store.save())
        try Data("invalid".utf8).write(to: url)
        store.reload()
        XCTAssertEqual(store.config.keyboard.profiles[0].name, "Current settings")
        XCTAssertNotNil(store.errorMessage)
    }

    func testFailedSaveDoesNotBroadcastConfiguration() throws {
        let url = try temporaryConfig()
        let store = PreferencesStore(configURL: url)
        try Data("invalid".utf8).write(to: url)
        let notification = expectation(description: "No config broadcast on failure")
        notification.isInverted = true
        let token = NotificationCenter.default.addObserver(forName: .configChanged, object: nil, queue: .main) { _ in notification.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }
        store.persist()
        wait(for: [notification], timeout: 0.1)
    }

    func testFutureConfigurationIsPreserved() throws {
        let url = try temporaryConfig()
        var config = ConductorConfig()
        config.version = 99
        let future = try JSONEncoder().encode(config)
        try future.write(to: url)
        let store = PreferencesStore(configURL: url)
        XCTAssertFalse(store.save())
        XCTAssertEqual(try Data(contentsOf: url), future)
    }

    func testBundledDefaultsAreValid() throws {
        let resource = try XCTUnwrap(Bundle.main.url(forResource: "DefaultConfig", withExtension: "json"))
        let config = try PreferencesStore.decode(Data(contentsOf: resource))
        XCTAssertNotNil(config.keyboard.currentProfile)
        XCTAssertEqual(Set(config.windows.shortcuts.map(\.action)), WindowShortcut.defaultActions)
    }

    func testValidationRejectsUnknownKeysAndInvalidScrollMomentum() throws {
        var config = ConductorConfig()
        config.keyboard.profiles[0].simpleRemaps = [.init(from: .init(key: "not_a_key", modifiers: []), to: .init(key: "escape", modifiers: []))]
        XCTAssertThrowsError(try config.validate())
        config.keyboard.profiles[0].simpleRemaps = []
        config.mouse.smoothScrolling.decayFactor = 1
        XCTAssertThrowsError(try config.validate())
    }

    func testLegacySimpleRemapDefaultsToEnabled() throws {
        let data = Data(#"{"from":{"key":"a","modifiers":[]},"to":{"key":"b","modifiers":[]}}"#.utf8)
        let remap = try JSONDecoder().decode(SimpleRemap.self, from: data)
        XCTAssertTrue(remap.enabled)
        let remapper = KeyRemapper()
        var disabled = remap
        disabled.enabled = false
        remapper.update(remaps: [disabled])
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        XCTAssertNil(remapper.apply(event: event))
    }

    func testCrossModuleWarningsAccountForRemappedOutputs() {
        var config = ConductorConfig()
        config.windows.shortcuts = [.init(action: .leftHalf, key: "b", modifiers: ["cmd"])]
        config.keyboard.profiles[0].simpleRemaps = [.init(from: .init(key: "a", modifiers: []), to: .init(key: "b", modifiers: ["cmd"]))]
        XCTAssertTrue(config.inputWarnings.contains { $0.contains("can trigger") })
        config.windows.enabled = false
        XCTAssertTrue(config.inputWarnings.isEmpty)
    }

    func testMouseConflictIdentityIgnoresModifierOrder() throws {
        let first = MouseGestureMapping(button: 3, triggerKeyCode: 0, triggerModifiers: ["cmd", "shift"])
        let second = MouseGestureMapping(button: 4, triggerKeyCode: 0, triggerModifiers: ["shift", "command"])
        XCTAssertEqual(first.id, second.id)
        var config = ConductorConfig()
        config.mouse.gestureMappings = [first, second]
        XCTAssertThrowsError(try config.validate())
    }
}

@MainActor
final class RuntimeRecoveryTests: XCTestCase {
    private final class Consumer: EventConsumer {
        var calls = 0
        func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
            calls += 1
            return Unmanaged.passUnretained(event)
        }
    }

    func testRetryReplacesConsumersInsteadOfDuplicatingThem() throws {
        let bus = EventBus.shared
        defer { bus.replaceConsumers([]) }
        let old = Consumer()
        let replacement = Consumer()
        bus.replaceConsumers([old])
        bus.replaceConsumers([replacement])
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        let proxy = try XCTUnwrap(CGEventTapProxy(bitPattern: 1))
        _ = bus.dispatch(proxy: proxy, type: .keyDown, event: event)
        XCTAssertEqual(old.calls, 0)
        XCTAssertEqual(replacement.calls, 1)
    }

    func testRecordedKeyReleaseBypassesRemapsAfterCaptureEnds() throws {
        let bus = EventBus.shared
        defer { bus.replaceConsumers([]) }
        let consumer = Consumer()
        bus.replaceConsumers([consumer])
        let proxy = try XCTUnwrap(CGEventTapProxy(bitPattern: 1))
        let down = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        let up = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false))
        bus.beginInputRecording()
        _ = bus.dispatch(proxy: proxy, type: .keyDown, event: down)
        bus.endInputRecording()
        _ = bus.dispatch(proxy: proxy, type: .keyUp, event: up)
        XCTAssertEqual(consumer.calls, 0)
        _ = bus.dispatch(proxy: proxy, type: .keyDown, event: down)
        XCTAssertEqual(consumer.calls, 1)
    }

    func testLoginRegistrationErrorsAreVisibleAndClearOnRetry() {
        var shouldFail = true
        var registrations = 0
        var removals = 0
        let manager = LoginItemManager(register: {
            registrations += 1
            if shouldFail { throw ConfigurationError(message: "Registration rejected") }
        }, unregister: { removals += 1 }, status: { .enabled })
        manager.setEnabled(true)
        XCTAssertNotNil(manager.errorMessage)
        shouldFail = false
        manager.setEnabled(true)
        XCTAssertNil(manager.errorMessage)
        manager.setEnabled(false)
        XCTAssertEqual(registrations, 2)
        XCTAssertEqual(removals, 1)
    }

    func testLoginRegistrationApprovalIsVisible() {
        let manager = LoginItemManager(register: {}, unregister: {}, status: { .requiresApproval })
        manager.setEnabled(true)
        XCTAssertNotNil(manager.errorMessage)
    }

    func testWindowMoveReportsRejectedAXWrites() {
        var reject = true
        var writes = 0
        let mover = WindowMover { _, _, _ in
            writes += 1
            return reject ? .cannotComplete : .success
        }
        let window = AXUIElementCreateApplication(getpid())
        let frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        XCTAssertFalse(mover.setFrame(frame, on: window))
        XCTAssertNotNil(mover.errorMessage)
        reject = false
        XCTAssertTrue(mover.setFrame(frame, on: window))
        XCTAssertNil(mover.errorMessage)
        XCTAssertEqual(writes, 8)
    }
}
