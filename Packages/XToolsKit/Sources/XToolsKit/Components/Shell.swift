import AppKit
import SwiftUI

// The window furniture every XTools app shares, taken from Spazju: sidebar rows and footers,
// notice strips under the toolbar, and sheet and section headers.

// MARK: - Sidebar

/// A sidebar row: icon and title, an optional accent dot, and a grey value on the right
/// (a size, a count). Use inside a `List` with the sidebar style; tag it as usual.
public struct SidebarRow: View {
    let title: String
    let systemImage: String
    var value: String?
    var marked: Bool
    var markHelp: String?
    var dimmed: Bool
    @Environment(\.xtoolsApp) private var app

    public init(
        _ title: String,
        systemImage: String,
        value: String? = nil,
        marked: Bool = false,
        markHelp: String? = nil,
        dimmed: Bool = false
    ) {
        self.title = title
        self.systemImage = systemImage
        self.value = value
        self.marked = marked
        self.markHelp = markHelp
        self.dimmed = dimmed
    }

    public var body: some View {
        HStack(spacing: XSpacing.s) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(dimmed ? Color.secondary : Color.primary)
            Spacer(minLength: XSpacing.xs)
            if marked {
                Circle()
                    .fill(XAccent.color(app))
                    .frame(width: 6, height: 6)
                    .help(markHelp ?? "")
                    .accessibilityLabel(markHelp ?? "Marked")
            }
            if let value {
                Text(value)
                    .font(XFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The strip pinned to the bottom of a sidebar: a disk meter, a status line, a project switcher.
/// Attach with `.safeAreaInset(edge: .bottom) { SidebarFooter { … } }`.
public struct SidebarFooter<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            content
        }
        .font(XFont.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, XSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Notices

/// A tinted strip across the top (or bottom) of a page for something that needs attention:
/// an error, a partial result, outside changes to review. A hairline separates it from the page.
public struct NoticeBar<Actions: View>: View {
    let title: String
    var detail: String?
    var symbol: String
    var color: Color
    var onDismiss: (() -> Void)?
    let actions: Actions

    public init(
        _ title: String,
        detail: String? = nil,
        symbol: String = XStatus.warning.symbol,
        color: Color = XStatus.warning.color,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.color = color
        self.onDismiss = onDismiss
        self.actions = actions()
    }

    public var body: some View {
        HStack(alignment: detail == nil ? .center : .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: XSpacing.xxs) {
                Text(title)
                    .font(XFont.secondary.weight(.semibold))
                    .lineLimit(2)
                if let detail {
                    Text(detail)
                        .font(XFont.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: XSpacing.l)
            actions
                .controlSize(.small)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, PageLayout.horizontalPadding)
        .padding(.vertical, 10)
        .background(color.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }
}

public extension NoticeBar where Actions == EmptyView {
    init(
        _ title: String,
        detail: String? = nil,
        symbol: String = XStatus.warning.symbol,
        color: Color = XStatus.warning.color,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(title, detail: detail, symbol: symbol, color: color, onDismiss: onDismiss) { EmptyView() }
    }
}

// MARK: - Headers

/// The top of a sheet or dialog: a title and, under it, a sentence in grey.
public struct SheetHeader: View {
    let title: String
    var detail: String?

    public init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: XSpacing.s) {
            Text(title)
                .font(XFont.pageTitle)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A heading for a group inside a page or sheet, with an optional count beside it.
public struct SectionTitle: View {
    let title: String
    var count: Int?

    public init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: XSpacing.s) {
            Text(title)
                .font(XFont.section)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text("\(count)")
                    .font(XFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

public extension View {
    /// The band at the top of a page: header, metrics and controls on the window background,
    /// with a hairline under it. Put `PageHeader` and friends inside, then the page's list or
    /// scroll view after it.
    func pageHeaderBand() -> some View {
        pagePadding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottom) { Divider() }
    }
}
