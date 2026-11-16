import SwiftUI
import AppKit
import XToolsKit

// MARK: - Brand

enum Brand {
    static let app = XToolsApp.direttur
    /// Direttur's violet, from XToolsKit. Tints switches, buttons and the selected sidebar row.
    static let accent = app.accent
}

/// One plain-language summary of whether Direttur is doing its job, shared by the menu bar popover
/// and the settings sidebar so they never disagree.
enum StatusSummary {
    static func describe(permissionsGranted: Bool, isRunning: Bool, isPaused: Bool) -> (text: String, color: Color) {
        if !permissionsGranted { return ("Permission needed", Color.orange) }
        if !isRunning { return ("Not running", Color.orange) }
        if isPaused { return ("Paused", Color.secondary) }
        return ("Active", Color.green)
    }
}

// MARK: - Shared components

// KeyCaps, StatusPill, Callout, Hint, EmptyRow, RowMenu and hoverHighlight come from XToolsKit,
// so every XTools app draws them the same way.

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    /// `.active` for windows that never become key (toasts, panels), which would otherwise look inactive.
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = state
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
        view.state = state
    }
}

// MARK: - Apps

/// The name and icon of an app, looked up from its bundle ID. Wildcards and unknown IDs fall back to the raw ID.
struct AppIdentity {
    let name: String
    let icon: NSImage?

    init(bundleID: String) {
        if !bundleID.isEmpty, !bundleID.contains("*"),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let shown = FileManager.default.displayName(atPath: url.path)
            name = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            name = bundleID.isEmpty ? "No app chosen" : bundleID
            icon = nil
        }
    }
}

struct AppIconView: View {
    let icon: NSImage?
    var size: CGFloat = 22

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: size * 0.7))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

/// Lets the person pick an app and returns its bundle ID.
func chooseApplicationBundleID() -> String? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return Bundle(url: url)?.bundleIdentifier
}

// MARK: - Settings page

/// The frame every settings pane sits in: Spazju's header band (title, subtitle and, for modules, the
/// on/off switch), then the pane's content. A module that is off dims its content.
struct SettingsPage<Content: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let enabled: Binding<Bool>?
    let content: Content

    init(title: String, subtitle: String, symbol: String, tint: Color,
         enabled: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.tint = tint
        self.enabled = enabled
        self.content = content()
    }

    private var isOff: Bool { enabled?.wrappedValue == false }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .disabled(isOff)
                .opacity(isOff ? 0.45 : 1)
                .animation(Motion.quick, value: isOff)
        }
    }

    /// Spazju's page header band: title with the subtitle beside it, the module switch on the right.
    /// `symbol` and `tint` still name the pane (the sidebar uses the same symbol).
    private var header: some View {
        PageHeader(title, subtitle: subtitle) {
            if let enabled {
                HStack(spacing: XSpacing.m) {
                    Text(enabled.wrappedValue ? "On" : "Off")
                        .font(XFont.secondary)
                        .foregroundStyle(.secondary)
                    Toggle(title, isOn: enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
        }
        .pageHeaderBand()
    }
}

// MARK: - Liquid Glass

/// Liquid Glass is the material of macOS 26. Direttur's own surfaces (the shelf, toasts, the convert
/// ring, the snap preview, the settings sidebar) use it when the app is built with the macOS 26 SDK
/// (Xcode 26) and runs on macOS 26 or later. Otherwise they keep a blurred material or their solid look,
/// so the project still builds with Xcode 16.
enum LiquidGlass {
    static var isAvailable: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }
}

extension View {
    /// Puts the view on a Liquid Glass surface of `shape` (tinted toward `tint`, if given), or on
    /// `fallback` where Liquid Glass is not available. Glass should not sit on glass: use it for
    /// floating surfaces, not for things inside one.
    @ViewBuilder
    func glassSurface<S: Shape>(in shape: S, tint: Color? = nil,
                                fallback: Material = .regularMaterial) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? Glass.regular, in: shape)
        } else {
            self.background(fallback, in: shape)
        }
        #else
        self.background(fallback, in: shape)
        #endif
    }
}

// MARK: - Shortcuts link

/// Every shortcut is set in the Input pane's list. Other panes show this row instead, which opens the list
/// filtered to their own.
struct ShortcutsLink: View {
    let text: String
    var filter: ShortcutsSettingsView.Filter = .all

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Open Shortcuts") { SettingsRouter.shared.showShortcuts(filter) }
        }
    }
}

// MARK: - Hosting view for floating panels

/// A hosting view for Direttur's floating panels (the shelf, toasts, the convert ring).
///
/// When a panel moves or resizes, NSHostingView brings its view graph up to date during AppKit's
/// constraints pass. Doing so can mark the view as needing constraints again, inside that same pass;
/// AppKit runs another pass, the same thing happens, and once the passes outnumber the views in the
/// window AppKit throws and the app dies (the shelf crash). A request made while this view is already
/// updating its constraints is carried over to the next turn of the run loop instead, so each pass
/// finishes and the update still happens, a moment later.
final class StableHostingView<Content: View>: NSHostingView<Content> {
    private var isUpdatingConstraints = false
    private var hasDeferredRequest = false

    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateConstraints() {
        isUpdatingConstraints = true
        defer { isUpdatingConstraints = false }
        super.updateConstraints()
    }

    override var needsUpdateConstraints: Bool {
        get { super.needsUpdateConstraints }
        set {
            guard newValue, isUpdatingConstraints else {
                super.needsUpdateConstraints = newValue
                return
            }
            guard !hasDeferredRequest else { return }
            hasDeferredRequest = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hasDeferredRequest = false
                self.needsUpdateConstraints = true
            }
        }
    }
}
