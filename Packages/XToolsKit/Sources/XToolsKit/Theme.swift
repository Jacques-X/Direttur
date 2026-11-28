import AppKit
import SwiftUI

// MARK: - Accent

public extension XToolsApp {
    /// The app's accent. Adapts to light and dark appearance.
    var accent: Color { Color(nsColor: nsAccent) }

    /// The app's accent for AppKit views and layers.
    var nsAccent: NSColor {
        let hex = accentHex
        return NSColor(name: NSColor.Name("XTools.\(rawValue).accent")) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(xtoolsHex: isDark ? hex.dark : hex.light)
        }
    }
}

extension NSColor {
    convenience init(xtoolsHex hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

// MARK: - Status colours

/// What a status means. Colour is never the only signal: pair it with a symbol or words.
public enum XStatus: Sendable {
    case success, warning, danger, info

    public var color: Color {
        switch self {
        case .success: .green
        case .warning: .orange
        case .danger: .red
        case .info: .secondary
        }
    }

    public var symbol: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "xmark.octagon.fill"
        case .info: "info.circle"
        }
    }
}

// MARK: - Environment

private struct XToolsAppKey: EnvironmentKey {
    static let defaultValue: XToolsApp? = nil
}

public extension EnvironmentValues {
    /// The XTools app this view belongs to, set by `.xtoolsStyle(_:)`.
    var xtoolsApp: XToolsApp? {
        get { self[XToolsAppKey.self] }
        set { self[XToolsAppKey.self] = newValue }
    }
}

public extension View {
    /// Applies an XTools app's look to a window's content: its accent on controls and selection,
    /// and the app identity that the shared components read. Put it on the root view of every
    /// window, popover and panel.
    func xtoolsStyle(_ app: XToolsApp) -> some View {
        tint(app.accent)
            .environment(\.xtoolsApp, app)
    }
}

public extension XToolsApp {
    /// The XTools app this process is, worked out from the main bundle's identifier.
    static let forMainBundle: XToolsApp? = {
        let id = Bundle.main.bundleIdentifier?.lowercased()
        return allCases.first { $0.bundleIdentifier.lowercased() == id }
    }()
}

/// The accent of the app a view belongs to: the one set by `.xtoolsStyle`, else the running
/// XTools app's (so windows opened outside the main scene still match), else the system accent.
struct XAccent {
    static func color(_ app: XToolsApp?) -> Color {
        (app ?? XToolsApp.forMainBundle)?.accent ?? .accentColor
    }
}
