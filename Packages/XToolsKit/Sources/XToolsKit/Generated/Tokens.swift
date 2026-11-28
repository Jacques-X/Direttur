// Generated from tokens/tokens.json by scripts/generate.py. Do not edit by hand.

import SwiftUI

/// The apps of the XTools family.
public enum XToolsApp: String, CaseIterable, Sendable {
    case spazju
    case direttur
    case folja
    case librerija

    /// The app's name, as shown in the menu bar, Finder and the Dock.
    public var name: String {
        switch self {
        case .spazju: "Spazju"
        case .direttur: "Direttur"
        case .folja: "Folja"
        case .librerija: "Librerija"
        }
    }

    /// What the Maltese name means in English.
    public var meaning: String {
        switch self {
        case .spazju: "space"
        case .direttur: "conductor"
        case .folja: "sheet"
        case .librerija: "library"
        }
    }

    /// One line on what the app is for.
    public var tagline: String {
        switch self {
        case .spazju: "Make room on your Mac, safely."
        case .direttur: "Keys, mouse and windows, in one place."
        case .folja: "LaTeX, edited on the page."
        case .librerija: "Your sources, as a map you can ask."
        }
    }

    /// The SF Symbol used for the app inside other UI (settings headers, about panels).
    public var symbol: String {
        switch self {
        case .spazju: "internaldrive"
        case .direttur: "rectangle.split.3x1"
        case .folja: "doc.text"
        case .librerija: "books.vertical"
        }
    }

    public var bundleIdentifier: String {
        switch self {
        case .spazju: "com.jacquesx.Spazju"
        case .direttur: "com.jacquesx.Direttur"
        case .folja: "com.jacquesx.Folja"
        case .librerija: "com.jacquesx.Librerija"
        }
    }

    /// Names the app went by before XTools. Used to find and move old data.
    public var legacyNames: [String] {
        switch self {
        case .spazju: ["Space"]
        case .direttur: ["Conductor"]
        case .folja: ["FoljaTeX"]
        case .librerija: ["Bibliotheca"]
        }
    }

    /// The app's accent, as (light, dark) sRGB hex.
    var accentHex: (light: UInt32, dark: UInt32) {
        switch self {
        case .spazju: (0x076FB8, 0x4098E3)
        case .direttur: (0x7756B1, 0x9D7DDC)
        case .folja: (0xB63B39, 0xE3645E)
        case .librerija: (0x0E8050, 0x43A573)
        }
    }
}

/// Spacing steps. Pick the nearest step instead of a one-off number.
public enum XSpacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 6
    public static let m: CGFloat = 8
    public static let l: CGFloat = 12
    public static let xl: CGFloat = 16
    public static let xxl: CGFloat = 24
    public static let xxxl: CGFloat = 32
}

/// Corner radii. Use with `style: .continuous`.
public enum XRadius {
    public static let keycap: CGFloat = 5
    public static let control: CGFloat = 6
    public static let callout: CGFloat = 8
    public static let tile: CGFloat = 10
    public static let card: CGFloat = 12
    public static let sheet: CGFloat = 16
}

/// Page insets and the widest a paragraph should run.
public enum XPage {
    public static let horizontal: CGFloat = 24
    public static let vertical: CGFloat = 18
    public static let maxTextWidth: CGFloat = 480
}

/// Opacities for fills, strokes and states, applied to `.primary`, `.secondary` or the accent.
public enum XOpacity {
    public static let subtle: Double = 0.06
    public static let hover: Double = 0.08
    public static let fill: Double = 0.12
    public static let selected: Double = 0.18
    public static let stroke: Double = 0.18
    public static let disabled: Double = 0.45
}

/// Animation durations in seconds.
public enum XDuration {
    public static let quick: Double = 0.14
    public static let standard: Double = 0.22
    public static let slow: Double = 0.36
}

/// Text styles by role. Every role is a system text style, so Dynamic Type and the
/// system font (SF Pro, SF Mono) come for free.
public enum XFont {
    public static let pageTitle: Font = .title3.weight(.semibold)
    public static let screenTitle: Font = .title2.weight(.semibold)
    public static let section: Font = .headline
    public static let body: Font = .body
    public static let secondary: Font = .callout
    public static let caption: Font = .caption
    public static let label: Font = .caption.weight(.semibold)
    public static let mono: Font = .caption.monospaced()
    public static let metric: Font = .title3.monospacedDigit().weight(.semibold)
}
