import Foundation

/// Parses ~/Library/Application Support/MacMouseFix/config.plist
/// and converts settings to Conductor MouseConfig format.
enum MacMouseFixImporter {

    static func run(from url: URL, into config: inout ConductorConfig) {
        guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else {
            print("[MacMouseFixImporter] Failed to parse \(url.path)")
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

        // Button mappings
        if let buttonConfig = dict["MFButtonConfig"] as? [[String: Any]] {
            var mappings: [ButtonMapping] = []
            for entry in buttonConfig {
                guard
                    let button = entry["button"] as? Int,
                    let actionName = entry["action"] as? String,
                    let action = mmfActionToMouseAction(actionName)
                else { continue }
                mappings.append(ButtonMapping(button: button, action: action))
            }
            if !mappings.isEmpty {
                config.mouse.buttonMappings = mappings
            }
        }

        print("[MacMouseFixImporter] Import complete.")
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
