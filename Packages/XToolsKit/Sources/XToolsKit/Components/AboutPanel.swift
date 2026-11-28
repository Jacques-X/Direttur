import AppKit
import SwiftUI

/// The shared About panel: icon, name, what the name means, version, and the XTools line.
/// Extra rows (tool versions and so on) go in `extra`.
public struct XToolsAboutView<Extra: View>: View {
    let app: XToolsApp
    @ViewBuilder var extra: () -> Extra

    public init(app: XToolsApp, @ViewBuilder extra: @escaping () -> Extra) {
        self.app = app
        self.extra = extra
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }

    public var body: some View {
        VStack(spacing: XSpacing.m) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text(app.name)
                .font(.title.weight(.semibold))
            Text("Maltese for “\(app.meaning)”")
                .font(XFont.secondary)
                .foregroundStyle(.secondary)
            Text(app.tagline)
                .font(XFont.secondary)
                .multilineTextAlignment(.center)
            Text(version)
                .font(XFont.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            extra()
            Divider().padding(.vertical, XSpacing.xs)
            HStack(spacing: XSpacing.s) {
                Text("Part of")
                Text("XTools").fontWeight(.semibold)
            }
            .font(XFont.caption)
            .foregroundStyle(.secondary)
        }
        .padding(XSpacing.xxl)
        .frame(width: 340)
        .xtoolsStyle(app)
    }
}

public extension XToolsAboutView where Extra == EmptyView {
    init(app: XToolsApp) {
        self.init(app: app, extra: { EmptyView() })
    }
}

/// Opens the shared About panel in its own small window. Call from the app menu's About item.
@MainActor
public enum XToolsAboutWindow {
    private static var window: NSWindow?

    public static func show<Extra: View>(_ app: XToolsApp, @ViewBuilder extra: @escaping () -> Extra) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: XToolsAboutView(app: app, extra: extra)))
            w.title = "About \(app.name)"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    public static func show(_ app: XToolsApp) {
        show(app) { EmptyView() }
    }
}
