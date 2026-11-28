import AppKit
import SwiftUI

/// Page insets. Same values as `XPage`, kept under the name the apps already use.
public enum PageLayout {
    public static let horizontalPadding: CGFloat = XPage.horizontal
    public static let verticalPadding: CGFloat = XPage.vertical
}

public extension View {
    /// The standard inset around a page's content.
    func pagePadding() -> some View {
        padding(.horizontal, PageLayout.horizontalPadding)
            .padding(.vertical, PageLayout.verticalPadding)
    }

    /// A raised group: control background, hairline border, card radius.
    func cardStyle() -> some View {
        padding(XSpacing.xl)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: XRadius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: XRadius.card, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(XOpacity.stroke))
            }
    }

    /// A light fill under the pointer, for rows and small buttons.
    func hoverHighlight(cornerRadius: CGFloat = XRadius.control) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius))
    }
}

public struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat
    @State private var hovering = false

    public init(cornerRadius: CGFloat = XRadius.control) {
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? XOpacity.hover : 0))
            )
            .onHover { hovering = $0 }
    }
}

/// The page header used by every section: one compact row with the title, a short
/// subtitle beside it, and section-level controls on the trailing edge.
public struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: () -> Trailing

    public init(
        _ title: String,
        subtitle: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: XSpacing.l) {
                titleBlock
                Spacer(minLength: XSpacing.l)
                trailing()
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) {
                titleBlock
                trailing()
            }
        }
    }

    private var titleBlock: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(XFont.pageTitle)
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(XFont.secondary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

public extension PageHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String) {
        self.init(title, subtitle: subtitle, trailing: { EmptyView() })
    }
}

/// Compact label-over-value metric.
public struct InlineMetric: View {
    let title: String
    let value: String
    var detail: String?

    public init(title: String, value: String, detail: String? = nil) {
        self.title = title
        self.value = value
        self.detail = detail
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: XSpacing.xxs) {
            Text(title)
                .font(XFont.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(XFont.metric)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What a whole page shows when there is nothing in it yet.
public struct EmptyStateView: View {
    let title: String
    let detail: String
    let systemImage: String
    var actionTitle: String?
    var action: (() -> Void)?

    public init(
        title: String,
        detail: String,
        systemImage: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(title)
                .font(XFont.pageTitle)
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: XPage.maxTextWidth)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(XSpacing.xxl)
    }
}

/// What a list shows before anything has been added.
public struct EmptyRow: View {
    let text: String
    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text)
            .font(XFont.secondary)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
