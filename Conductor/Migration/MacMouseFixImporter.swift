import Foundation

/// Parses ~/Library/Application Support/MacMouseFix/config.plist
/// and converts settings to Conductor MouseConfig format.
enum MacMouseFixImporter {

    static func run(from url: URL, into config: inout ConductorConfig) {
        guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else {
            Log.migration.error("Mac Mouse Fix: could not parse \(url.path, privacy: .public)")
            return
        }

        // Scroll config
        if let scrollConfig = dict["MFScrollConfig"] as? [String: Any] {
            if let smoothEnabled = scrollConfig["smoothEnabled"] as? Bool {
                config.mouse.smoothScrolling.enabled = smoothEnabled
            }
            if let speed = scrollConfig["scrollSpeedMultiplier"] as? Double {
                config.mouse.smoothScrolling.speedMultiplier = max(0.5, min(3.0, speed))
            }
        }

        // Button mappings. They become gesture mappings (click action), replacing any existing
        // mapping for the same button. Writing the legacy `button_mappings` list had no effect,
        // because gesture mappings take precedence whenever there are any (and the defaults have some).
        if let buttonConfig = dict["MFButtonConfig"] as? [[String: Any]] {
            for entry in buttonConfig {
                guard
                    let button = entry["button"] as? Int,
                    let actionName = entry["action"] as? String,
                    let action = mmfActionToMouseAction(actionName)
                else { continue }
                let mapping = MouseGestureMapping(button: button, clickAction: action)
                config.mouse.gestureMappings.removeAll { $0.triggerID == mapping.triggerID }
                config.mouse.gestureMappings.append(mapping)
            }
        }

        Log.migration.info("Mac Mouse Fix: import complete.")
    }

    // MARK: - Helpers

    private static func mmfActionToMouseAction(_ name: String) -> MouseButtonAction? {
        let map: [String: MouseButtonAction] = [
            "back":             .back,
            "forward":          .forward,
            "missionControl":   .missionControl,
            "appExpose":        .appExpose,
            "launchpad":        .launchpad,
            "showDesktop":      .showDesktop,
            "middleClick":      .middleClick,
        ]
        return map[name]
    }
}
