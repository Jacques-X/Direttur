import SwiftUI
import XToolsKit

/// Which settings pane is showing. The menu bar popover and `direttur://settings` links set it.
final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab: SettingsView.Tab = .general
    /// Which half of the Input pane is showing.
    @Published var inputPage: InputSettingsView.Page = .shortcuts
    /// Which shortcuts the list shows; other panes open it filtered to their own.
    @Published var shortcutsFilter: ShortcutsSettingsView.Filter = .all

    func showShortcuts(_ filter: ShortcutsSettingsView.Filter = .all) {
        shortcutsFilter = filter
        inputPage = .shortcuts
        tab = .input
    }

    /// The settings for one module: Keyboard, Mouse and Windows share the Input pane's options.
    func open(_ module: DiretturModule) {
        if module.settingsTab == .input { inputPage = .options }
        tab = module.settingsTab
    }

    /// A pane by name, as in `direttur://settings/mouse`. Older pane names still land in the right place.
    func open(pane name: String) {
        let name = name.lowercased()
        if name == "shortcuts" { showShortcuts(); return }
        if let module = DiretturModule.allCases.first(where: { $0.rawValue.lowercased() == name }) {
            open(module)
        } else if let tab = SettingsView.Tab.allCases.first(where: { $0.rawValue.lowercased() == name }) {
            self.tab = tab
        }
    }
}

/// The parts of Direttur that switch on and off: the menu bar tiles, and the switches in Settings.
enum DiretturModule: String, CaseIterable, Identifiable {
    case keyboard = "Keyboard"
    case mouse = "Mouse"
    case windows = "Windows"
    case strip = "Strip"
    case shelf = "Shelf"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .keyboard: return "keyboard"
        case .mouse:    return "cursorarrow"
        case .windows:  return "rectangle.3.group"
        case .strip:    return "rectangle.split.3x1"
        case .shelf:    return "tray.full"
        }
    }

    var color: Color {
        switch self {
        case .keyboard: return .blue
        case .mouse:    return .orange
        case .windows:  return .purple
        case .strip:    return .teal
        case .shelf:    return .pink
        }
    }

    var enabledKeyPath: WritableKeyPath<DiretturConfig, Bool> {
        switch self {
        case .keyboard: return \DiretturConfig.keyboard.enabled
        case .mouse:    return \DiretturConfig.mouse.enabled
        case .windows:  return \DiretturConfig.windows.enabled
        case .strip:    return \DiretturConfig.strip.enabled
        case .shelf:    return \DiretturConfig.shelf.enabled
        }
    }

    /// Where this module's settings are.
    var settingsTab: SettingsView.Tab {
        switch self {
        case .keyboard, .mouse, .windows: return .input
        case .strip: return .strip
        case .shelf: return .shelf
        }
    }
}

struct SettingsView: View {

    enum Tab: String, CaseIterable, Identifiable {
        case general = "General"
        /// Keyboard, mouse and windows together: every shortcut in one list, and their options.
        case input = "Input"
        case strip = "Strip"
        case shelf = "Shelf"

        var id: String { rawValue }

        /// The modules this pane covers: Input is Keyboard, Mouse and Windows together.
        var modules: [DiretturModule] {
            switch self {
            case .general: return []
            case .input:   return [.keyboard, .mouse, .windows]
            case .strip:   return [.strip]
            case .shelf:   return [.shelf]
            }
        }

        var isModule: Bool { !modules.isEmpty }

        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .input:   return "command"
            case .strip:   return DiretturModule.strip.icon
            case .shelf:   return DiretturModule.shelf.icon
            }
        }

        var color: Color {
            switch self {
            case .general: return .gray
            case .input:   return .indigo
            case .strip:   return DiretturModule.strip.color
            case .shelf:   return DiretturModule.shelf.color
            }
        }

        /// On while any of its modules is on (General is always on).
        func isOn(in config: DiretturConfig) -> Bool {
            modules.isEmpty || modules.contains { config[keyPath: $0.enabledKeyPath] }
        }

        /// Switches all of its modules together.
        func setOn(_ isOn: Bool, in config: inout DiretturConfig) {
            for module in modules { config[keyPath: module.enabledKeyPath] = isOn }
        }
    }

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @ObservedObject private var router = SettingsRouter.shared
    @ObservedObject private var bus = EventBus.shared

    var body: some View {
        // The same window layout as Spazju: a standard sidebar (Liquid Glass on macOS 26) and the pane.
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .xtoolsStyle(Brand.app)
        .frame(minWidth: 720, minHeight: 520)
        .background(tabShortcuts)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            sidebarRow(.general)
            Section("Modules") {
                ForEach(Tab.allCases.filter { $0.isModule }) { tab in
                    sidebarRow(tab)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { sidebarStatus }
        .navigationTitle("Direttur")
        .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
    }

    /// List selection needs an optional binding; the router's pane is never nil.
    private var sidebarSelection: Binding<Tab?> {
        Binding(
            get: { router.tab },
            set: { if let tab = $0 { router.tab = tab } }
        )
    }

    private func sidebarRow(_ tab: Tab) -> some View {
        let isOn = tab.isOn(in: prefs.config)
        return SidebarRow(
            tab.rawValue,
            systemImage: tab.icon,
            value: tab.isModule && !isOn ? "Off" : nil,
            dimmed: !isOn
        )
        .tag(tab)
        .accessibilityLabel(tab.rawValue)
    }

    private var sidebarStatus: some View {
        let status = StatusSummary.describe(permissionsGranted: permissions.allGranted,
                                            isRunning: bus.isRunning, isPaused: bus.isPaused)
        return SidebarFooter {
            HStack(spacing: XSpacing.m) {
                Circle().fill(status.color).frame(width: 8, height: 8)
                Text(status.text)
                Spacer(minLength: 0)
                Button {
                    bus.togglePaused()
                } label: {
                    Image(systemName: bus.isManuallyPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.borderless)
                .disabled(!bus.isRunning)
                .help(bus.isManuallyPaused ? "Resume Direttur" : "Pause Direttur")
            }
        }
    }

    // MARK: - Detail

    private var detail: some View {
        Group {
            switch router.tab {
            case .general: GeneralSettingsView()
            case .input:   InputSettingsView()
            case .strip:   StripSettingsView()
            case .shelf:   ShelfSettingsView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .safeAreaInset(edge: .top, spacing: 0) { notices }
    }

    /// Invisible buttons that give ⌘1…⌘4 to the panes.
    private var tabShortcuts: some View {
        HStack {
            ForEach(Array(Tab.allCases.enumerated()), id: \.offset) { index, tab in
                Button(tab.rawValue) { router.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - Notices

    @ViewBuilder
    private var notices: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !prefs.config.inputWarnings.isEmpty {
                let warnings = prefs.config.inputWarnings
                NoticeBar("Input assignment warnings (\(warnings.count))",
                          detail: (warnings.prefix(3) + (warnings.count > 3 ? ["and \(warnings.count - 3) more"] : []))
                            .joined(separator: "\n"))
            }
            if let error = prefs.errorMessage {
                NoticeBar("The settings file has a problem", detail: error,
                          symbol: XStatus.danger.symbol, color: XStatus.danger.color) {
                    Button("Recovery Settings") { router.tab = .general }
                }
            }
        }
    }
}

// MARK: - Input

/// Keyboard, mouse and windows in one pane: the shortcut list they share, and their options on one page.
struct InputSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case shortcuts = "Shortcuts"
        case options = "Options"
        var id: String { rawValue }
    }

    @EnvironmentObject var prefs: PreferencesStore
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        SettingsPage(title: "Input",
                     subtitle: "Every key remap, shortcut and button action, and how the keyboard, mouse and windows behave.",
                     symbol: "command", tint: .indigo,
                     enabled: Binding(
                        get: { SettingsView.Tab.input.isOn(in: prefs.config) },
                        set: { SettingsView.Tab.input.setOn($0, in: &prefs.config); prefs.persist() }
                     )) {
            VStack(spacing: 0) {
                Picker("Show", selection: $router.inputPage) {
                    ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.bottom, 4)

                switch router.inputPage {
                case .shortcuts:
                    ShortcutsSettingsView()
                case .options:
                    Form {
                        KeyboardSettingsView()
                        MouseSettingsView()
                        WindowSettingsView()
                    }
                    .formStyle(.grouped)
                }
            }
        }
    }
}

/// The first section of a module's options: what it is, with its on/off switch.
struct ModuleSwitchSection: View {
    let module: DiretturModule
    let detail: String
    @EnvironmentObject var prefs: PreferencesStore

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { prefs.config[keyPath: module.enabledKeyPath] },
                set: { isOn in
                    withAnimation(Motion.quick) { prefs.config[keyPath: module.enabledKeyPath] = isOn }
                    prefs.persist()
                }
            )) {
                HStack(spacing: 10) {
                    Image(systemName: module.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(module.color.gradient))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(module.rawValue).font(.headline)
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.switch)
        }
    }
}

extension View {
    /// Dims a module's options and stops them being changed while the module is off.
    func moduleContent(isOn: Bool) -> some View {
        disabled(!isOn)
            .opacity(isOn ? 1 : 0.45)
            .animation(Motion.quick, value: isOn)
    }
}
