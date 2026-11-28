import AppKit
import SwiftUI

/// A short status word in an accent-tinted capsule.
public struct StatusBadge: View {
    let text: String
    var color: Color?
    @Environment(\.xtoolsApp) private var app

    public init(text: String, color: Color? = nil) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        let tint = color ?? XAccent.color(app)
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, XSpacing.s)
            .padding(.vertical, 1.5)
            .foregroundStyle(tint)
            .background(tint.opacity(XOpacity.fill), in: Capsule())
    }
}

/// A coloured dot and a word in a tinted capsule, for on/off and health states.
public struct StatusPill: View {
    let text: String
    let color: Color

    public init(text: String, color: Color) {
        self.text = text
        self.color = color
    }

    public init(text: String, status: XStatus) {
        self.init(text: text, color: status.color)
    }

    public var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, XSpacing.m)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.15)))
    }
}

/// A tinted note with an icon, for warnings and explanations that need to be noticed.
public struct Callout: View {
    let text: String
    var icon: String
    var color: Color

    public init(text: String, icon: String = "exclamationmark.triangle.fill", color: Color = .orange) {
        self.text = text
        self.icon = icon
        self.color = color
    }

    public var body: some View {
        HStack(alignment: .top, spacing: XSpacing.m) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text)
                .font(XFont.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: XRadius.callout, style: .continuous).fill(color.opacity(XOpacity.fill)))
    }
}

/// Small explanatory text under a control.
public struct Hint: View {
    let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text)
            .font(XFont.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Draws a shortcut such as "⌃⌥←" as separate key caps: one per modifier, then the key.
public struct KeyCaps: View {
    let display: String

    private static let modifierGlyphs: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]

    public init(display: String) { self.display = display }

    private var parts: [String] {
        var caps: [String] = []
        var rest = ""
        for ch in display {
            if rest.isEmpty && Self.modifierGlyphs.contains(ch) {
                caps.append(String(ch))
            } else {
                rest.append(ch)
            }
        }
        if !rest.isEmpty { caps.append(rest) }
        return caps
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                Text(part)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(
                        RoundedRectangle(cornerRadius: XRadius.keycap, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: XRadius.keycap, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display)
    }
}

/// The "…" button at the end of a list row.
public struct RowMenu<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        Menu { content } label: {
            Image(systemName: "ellipsis.circle")
                .imageScale(.large)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
    }
}

/// A rounded tile with a white SF Symbol on a gradient: the header of a settings pane,
/// a module in a list. Takes the app's accent unless given a tint.
public struct SymbolTile: View {
    let symbol: String
    var tint: Color?
    var size: CGFloat
    @Environment(\.xtoolsApp) private var app

    public init(symbol: String, tint: Color? = nil, size: CGFloat = 40) {
        self.symbol = symbol
        self.tint = tint
        self.size = size
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                    .fill((tint ?? XAccent.color(app)).gradient)
            )
            .accessibilityHidden(true)
    }
}
