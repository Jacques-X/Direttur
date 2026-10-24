import Foundation
import AppKit

/// Parses ~/Library/Application Support/Rectangle/RectangleConfig.json
/// and converts shortcuts to Conductor WindowShortcut format.
enum RectangleImporter {

    static func run(from url: URL, into config: inout ConductorConfig) {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let shortcuts = root["shortcuts"] as? [String: [String: Any]]
        else {
            Log.migration.error("Rectangle: could not parse \(url.path, privacy: .public)")
            return
        }

        var imported: [WindowShortcut] = []

        for (actionName, shortcutDict) in shortcuts {
            guard
                let keyCode = shortcutDict["keyCode"] as? Int,
                let modifierFlags = shortcutDict["modifierFlags"] as? Int,
                let action = rectangleActionToWindowAction(actionName)
            else { continue }

            guard let keyName = KeyCodes.name(for: CGKeyCode(keyCode)) else { continue }
            let modifiers = nsModifiersToStrings(NSEvent.ModifierFlags(rawValue: UInt(modifierFlags)))

            imported.append(WindowShortcut(action: action, key: keyName, modifiers: modifiers))
        }

        if !imported.isEmpty {
            config.windows.shortcuts = imported
        }

        Log.migration.info("Rectangle: imported \(imported.count) shortcuts.")
    }

    // MARK: - Helpers

    private static func rectangleActionToWindowAction(_ name: String) -> WindowAction? {
        let map: [String: WindowAction] = [
            "leftHalf":           .leftHalf,
            "rightHalf":          .rightHalf,
            "topHalf":            .topHalf,
            "bottomHalf":         .bottomHalf,
            "topLeft":            .topLeft,
            "topRight":           .topRight,
            "bottomLeft":         .bottomLeft,
            "bottomRight":        .bottomRight,
            "leftThird":          .leftThird,
            "centerThird":        .centerThird,
            "rightThird":         .rightThird,
            "leftTwoThirds":      .leftTwoThirds,
            "rightTwoThirds":     .rightTwoThirds,
            "maximize":           .maximize,
            "almostMaximize":     .almostMaximize,
            "maximizeHeight":     .maximizeHeight,
            "center":             .center,
            "larger":             .makeLarger,
            "smaller":            .makeSmaller,
            "nextDisplay":        .moveToNextDisplay,
            "previousDisplay":    .moveToPrevDisplay,
            "restore":            .undo,
        ]
        return map[name]
    }

    private static func nsModifiersToStrings(_ flags: NSEvent.ModifierFlags) -> [String] {
        var mods: [String] = []
        if flags.contains(.control) { mods.append("ctrl") }
        if flags.contains(.option)  { mods.append("option") }
        if flags.contains(.command) { mods.append("cmd") }
        if flags.contains(.shift)   { mods.append("shift") }
        return mods
    }
}
