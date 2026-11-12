import SwiftUI

/// Which settings pane is showing. The menu bar popover and `conductor://settings` links set it.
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
    func open(_ module: ConductorModule) {
        if module.settingsTab == .input { inputPage = .options }
        tab = module.settingsTab
    }

    /// A pane by name, as in `conductor://settings/mouse`. Older pane names still land in the right place.
    func open(pane name: String) {
        let name = name.lowercased()
        if name == "shortcuts" { showShortcuts(); return }
        if let module = ConductorModule.allCases.first(where: { $0.rawValue.lowercased() == name }) {
            open(module)
        } else if let tab = SettingsView.Tab.allCases.first(where: { $0.rawValue.lowercased() == name }) {
            self.tab = tab
        }
    }
}

/// The parts of Conductor that switch on and off: the menu bar tiles, and the switches in Settings.
enum ConductorModule: String, CaseIterable, Identifiable {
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

    var enabledKeyPath: WritableKeyPath<ConductorConfig, Bool> {
        switch self {
        case .keyboard: return \ConductorConfig.keyboard.enabled
        case .mouse:    return \ConductorConfig.mouse.enabled
        case .windows:  return \ConductorConfig.windows.enabled
        case .strip:    return \ConductorConfig.strip.enabled
        case .shelf:    return \ConductorConfig.shelf.enabled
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
        var modules: [ConductorModule] {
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
            case .strip:   return ConductorModule.strip.icon
            case .shelf:   return ConductorModule.shelf.icon
            }
        }

        var color: Color {
            switch self {
            case .general: return .gray
            case .input:   return .indigo
            case .strip:   return ConductorModule.strip.color
            case .shelf:   return ConductorModule.shelf.color
            }
        }

        /// On while any of its modules is on (General is always on).
        func isOn(in config: ConductorConfig) -> Bool {
            modules.isEmpty || modules.contains { config[keyPath: $0.enabledKeyPath] }
        }

        /// Switches all of its modules together.
        func setOn(_ isOn: Bool, in config: inout ConductorConfig) {
            for module in modules { config[keyPath: module.enabledKeyPath] = isOn }
        }
    }

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @ObservedObject private var router = SettingsRouter.shared
    @ObservedObject private var bus = EventBus.shared

    var body: some View {
        HStack(spacing: 0) {
            if LiquidGlass.isAvailable {
                // A floating glass sidebar, inset from the window edge, with the window buttons inside it.
                sidebar
                    .glassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(8)
            } else {
                sidebar
                    .background(VisualEffectView(material: .sidebar))
                Divider()
            }
            detail
        }
        .tint(Brand.accent)
        .frame(minWidth: 720, minHeight: 520)
        .background(tabShortcuts)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                sidebarRow(.general)
                Text("MODULES")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.top, 16)
                    .padding(.bottom, 4)
                ForEach(Tab.allCases.filter { $0.isModule }) { tab in
                    sidebarRow(tab)
                }
            }
            .padding(.horizontal, 10)
            // Clears the window's traffic-light buttons (the glass sidebar already sits 8 points in).
            .padding(.top, LiquidGlass.isAvailable ? 36 : 44)

            Spacer(minLength: 0)
            sidebarStatus
        }
        .frame(width: 200)
    }

    private func sidebarRow(_ tab: Tab) -> some View {
        let selected = router.tab == tab
        let isOn = tab.isOn(in: prefs.config)
        return Button {
            router.tab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tab.color.gradient))
                    .opacity(isOn ? 1 : 0.4)
                Text(tab.rawValue)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(isOn ? Color.primary : Color.secondary)
                Spacer(minLength: 0)
                if tab.isModule && !isOn {
                    Text("Off").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Brand.accent.opacity(0.18) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sidebarStatus: some View {
        let status = StatusSummary.describe(permissionsGranted: permissions.allGranted,
                                            isRunning: bus.isRunning, isPaused: bus.isPaused)
        return HStack(spacing: 8) {
            Circle().fill(status.color).frame(width: 8, height: 8)
            Text(status.text).font(.caption.weight(.medium))
            Spacer(minLength: 0)
            Button {
                bus.togglePaused()
            } label: {
                Image(systemName: bus.isManuallyPaused ? "play.fill" : "pause.fill").font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(!bus.isRunning)
            .help(bus.isManuallyPaused ? "Resume Conductor" : "Pause Conductor")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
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
        .padding(.top, 28)   // clears the transparent title bar
        .safeAreaInset(edge: .bottom, spacing: 0) { notices }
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
                DisclosureGroup("Input assignment warnings (\(prefs.config.inputWarnings.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(prefs.config.inputWarnings, id: \.self) { Text($0).font(.caption) }
                        }
                    }.frame(maxHeight: 120)
                }
                .foregroundStyle(.orange)
                .padding(12)
                .background(.regularMaterial)
            }
            if let error = prefs.errorMessage {
                HStack {
                    Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Recovery Settings") { router.tab = .general }
                }
                .padding(12)
                .background(.regularMaterial)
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
    let module: ConductorModule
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
