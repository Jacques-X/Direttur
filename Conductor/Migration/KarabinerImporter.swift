import Foundation

/// Parses ~/.config/karabiner/karabiner.json and converts rules to Conductor format.
enum KarabinerImporter {

    static func run(from url: URL, into config: inout ConductorConfig) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profiles = root["profiles"] as? [[String: Any]],
              let first = profiles.first
        else {
            Log.migration.error("Karabiner: could not parse \(url.path, privacy: .public)")
            return ["Karabiner-Elements config could not be parsed."]
        }

        // Find the active profile; fall back to the first profile or create a new one.
        let activeId = config.keyboard.activeProfile
        var profile = config.keyboard.profiles.first(where: { $0.id == activeId })
            ?? config.keyboard.profiles.first
            ?? KeyboardProfile()

        // Simple modifications
        if let simpleMods = first["simple_modifications"] as? [[String: Any]] {
            let remaps = simpleMods.compactMap { parseSimpleRemap($0) }
            profile.simpleRemaps.append(contentsOf: remaps)
        }

        var unsupportedCount = 0
        var pointingButtonCount = 0
        // Complex modifications
        if let complexMods = first["complex_modifications"] as? [String: Any],
           let rules = complexMods["rules"] as? [[String: Any]] {
            for rule in rules {
                if let manipulators = rule["manipulators"] as? [[String: Any]] {
                    for manipulator in manipulators {
                        if let mapping = parsePointingButtonMapping(manipulator) {
                            replaceMouseGestureMapping(mapping, in: &config)
                            pointingButtonCount += 1
                        } else if let modification = parseManipulator(manipulator) {
                            profile.complexModifications.append(modification)
                        } else {
                            unsupportedCount += 1
                        }
                    }
                }
            }
        }

        if let idx = config.keyboard.profiles.firstIndex(where: { $0.id == profile.id }) {
            config.keyboard.profiles[idx] = profile
        } else {
            config.keyboard.profiles.append(profile)
        }

        Log.migration.info("Karabiner: imported \(profile.simpleRemaps.count) simple remaps, \(profile.complexModifications.count) complex modifications, \(pointingButtonCount) pointing-button triggers.")
        return unsupportedCount == 0
            ? []
            : ["Karabiner-Elements: skipped \(unsupportedCount) unsupported manipulators. Conductor supports simple remaps, tap-hold rules, and keyboard-triggered pointing buttons."]
    }

    // MARK: - Parsers

    private static func parseSimpleRemap(_ dict: [String: Any]) -> SimpleRemap? {
        guard
            let from = dict["from"] as? [String: Any],
            let fromKey = from["key_code"] as? String,
            let toArr = dict["to"] as? [[String: Any]],
            let toFirst = toArr.first,
            let toKey = toFirst["key_code"] as? String
        else { return nil }

        let fromMods: [String] = {
            guard let m = from["modifiers"] as? [String: Any],
                  let mandatory = m["mandatory"] as? [String] else { return [] }
            return mandatory.map { normaliseModifier($0) }
        }()

        let toMods: [String] = {
            guard let m = toFirst["modifiers"] as? [String] else { return [] }
            return m.map { normaliseModifier($0) }
        }()

        return SimpleRemap(
            from: KeySpec(key: normaliseKeyName(fromKey), modifiers: fromMods),
            to: KeySpec(key: normaliseKeyName(toKey), modifiers: toMods)
        )
    }

    private static func parseManipulator(_ dict: [String: Any]) -> ComplexModification? {
        guard
            dict["type"] as? String == "basic",
            let from = dict["from"] as? [String: Any],
            let fromKey = from["key_code"] as? String
        else { return nil }

        let fromMods: [String] = {
            guard let m = from["modifiers"] as? [String: Any],
                  let mandatory = m["mandatory"] as? [String] else { return [] }
            return mandatory.map { normaliseModifier($0) }
        }()

        let fromSpec = KeySpec(key: normaliseKeyName(fromKey), modifiers: fromMods)
        let description = dict["description"] as? String ?? "Imported rule"

        // Tap-vs-hold pattern: to_if_alone + to_if_held_down
        if let tapArr = dict["to_if_alone"] as? [[String: Any]],
           let tapFirst = tapArr.first,
           let tapKey = tapFirst["key_code"] as? String,
           let holdArr = dict["to_if_held_down"] as? [[String: Any]],
           let holdFirst = holdArr.first,
           let holdKey = holdFirst["key_code"] as? String {

            let tapSpec = KeySpec(key: normaliseKeyName(tapKey), modifiers: [])
            let holdSpec = KeySpec(key: normaliseKeyName(holdKey), modifiers: [])
            let threshold = dict["parameters"] as? [String: Any],
                thresholdMs = (threshold?["basic.to_if_alone_timeout_milliseconds"] as? Int) ?? 250

            return ComplexModification(
                id: UUID().uuidString,
                description: description,
                enabled: true,
                type: .tapHold,
                from: fromSpec,
                tap: tapSpec,
                hold: holdSpec,
                tapThresholdMs: thresholdMs
            )
        }

        // Basic remap with just "to"
        if let toArr = dict["to"] as? [[String: Any]],
           let toFirst = toArr.first,
           let toKey = toFirst["key_code"] as? String {

            let toMods: [String] = (toFirst["modifiers"] as? [String] ?? []).map { normaliseModifier($0) }
            let toSpec = KeySpec(key: normaliseKeyName(toKey), modifiers: toMods)

            return ComplexModification(
                id: UUID().uuidString,
                description: description,
                enabled: true,
                type: .tapHold,
                from: fromSpec,
                tap: nil,
                hold: toSpec,
                tapThresholdMs: 200
            )
        }

        return nil
    }

    private static func parsePointingButtonMapping(_ dict: [String: Any]) -> MouseGestureMapping? {
        guard
            dict["type"] as? String == "basic",
            let from = dict["from"] as? [String: Any],
            let fromKey = from["key_code"] as? String,
            let toArr = dict["to"] as? [[String: Any]],
            let toFirst = toArr.first,
            let pointingButton = toFirst["pointing_button"] as? String,
            let button = pointingButtonNumber(pointingButton),
            let triggerCode = KeyCodes.code(for: normaliseKeyName(fromKey))
        else { return nil }

        let fromMods: [String] = {
            guard let m = from["modifiers"] as? [String: Any],
                  let mandatory = m["mandatory"] as? [String] else { return [] }
            return mandatory.map { normaliseModifier($0) }
        }()

        return MouseGestureMapping(
            button: button,
            triggerKeyCode: Int(triggerCode),
            triggerModifiers: fromMods,
            clickAction: defaultAction(forPointingButton: button)
        )
    }

    private static func replaceMouseGestureMapping(_ mapping: MouseGestureMapping, in config: inout ConductorConfig) {
        config.mouse.gestureMappings.removeAll { $0.triggerID == mapping.triggerID }
        config.mouse.gestureMappings.append(mapping)
    }

    private static func pointingButtonNumber(_ value: String) -> Int? {
        guard value.hasPrefix("button") else { return nil }
        return Int(value.dropFirst("button".count))
    }

    private static func defaultAction(forPointingButton button: Int) -> MouseButtonAction {
        switch button {
        case 3: return .middleClick
        case 4: return .back
        case 5: return .forward
        default: return .none
        }
    }

    // MARK: - Name normalisation

    private static func normaliseKeyName(_ karabinerName: String) -> String {
        // Karabiner uses snake_case identical to our format for most keys
        let map: [String: String] = [
            "left_arrow": "left",
            "right_arrow": "right",
            "up_arrow": "up",
            "down_arrow": "down",
            "delete_or_backspace": "delete_or_backspace",
            "delete_forward": "delete_forward",
            "return_or_enter": "return",
            "left_command": "left_cmd",
            "right_command": "right_cmd",
            "left_control": "left_ctrl",
            "right_control": "right_ctrl",
            "left_option": "left_option",
            "right_option": "right_option",
            "left_shift": "left_shift",
            "right_shift": "right_shift",
        ]
        return map[karabinerName] ?? karabinerName
    }

    private static func normaliseModifier(_ karabinerMod: String) -> String {
        let map: [String: String] = [
            "left_command": "cmd", "right_command": "cmd", "command": "cmd",
            "left_control": "ctrl", "right_control": "ctrl", "control": "ctrl",
            "left_option": "option", "right_option": "option", "option": "option",
            "left_shift": "shift", "right_shift": "shift", "shift": "shift",
        ]
        return map[karabinerMod.lowercased()] ?? karabinerMod
    }
}
