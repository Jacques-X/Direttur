import SwiftUI
import AppKit
import XToolsKit

struct StripSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @State private var conflicts: [String] = []
    @State private var verticalConflicts: [String] = []
    @State private var newExcludedApp = ""

    private static let modifierChoices = ["option", "ctrl", "cmd", "shift"]

    private static func modifierLabel(_ value: String) -> String {
        switch value {
        case "option": return "⌥ Option"
        case "ctrl": return "⌃ Control"
        case "cmd": return "⌘ Command"
        default: return "⇧ Shift"
        }
    }

    var body: some View {
        SettingsPage(title: "Strip",
                     subtitle: "Windows sit side by side on one strip per display, and the screen scrolls along it.",
                     symbol: "rectangle.split.3x1", tint: .teal,
                     enabled: binding(\.enabled)) {
            Form {
                layoutSection
                swipeSection
                overviewSection
                displaysSection
                excludedAppsSection
                Section("Shortcuts") {
                    ShortcutsLink(text: "Strip shortcuts (focus, move, width, overview, pin…) are in Input › Shortcuts, with the keyboard, mouse and window ones.",
                                  filter: .strip)
                    Button("Use Suggested Shortcuts") {
                        prefs.config.strip.shortcuts = StripShortcut.suggested
                        prefs.persist()
                    }
                }
            }
            .formStyle(.grouped)
        }
        .onAppear(perform: refreshConflicts)
    }

    // MARK: - Sections

    private var layoutSection: some View {
        Section("Layout") {
            Toggle("Give every window its own full-width screen", isOn: binding(\.screenPerWindow))
            Hint("Like full-screen apps side by side: no gaps between windows, and each window can be resized to anything inside its screen.")
            if !prefs.config.strip.screenPerWindow {
                Stepper("Gap between windows: \(Int(prefs.config.strip.gap)) pt",
                        value: binding(\.gap), in: 0...40, step: 2)
            }
            Stepper("Screen edge padding: \(Int(prefs.config.strip.outerPadding)) pt",
                    value: binding(\.outerPadding), in: 0...40, step: 2)
            Picker("New window width", selection: binding(\.newWindowWidth)) {
                ForEach(widthChoices, id: \.self) { value in
                    Text("\(Int((value * 100).rounded()))%").tag(value)
                }
            }
            Toggle("Center the focused window", isOn: binding(\.centerFocused))
        }
    }

    private var swipeSection: some View {
        Section("Swipe and Scroll") {
            Toggle("Scroll the strip with a trackpad swipe", isOn: binding(\.swipe.enabled))
            if prefs.config.strip.swipe.enabled {
                Picker("Fingers", selection: fingerBinding) {
                    Text("Three").tag(3)
                    Text("Four").tag(4)
                }
                .pickerStyle(.segmented)
                HStack {
                    Text("Sensitivity")
                    Slider(value: Binding(
                        get: { prefs.config.strip.swipe.sensitivity },
                        set: { prefs.config.strip.swipe.sensitivity = $0 }
                    ), in: 0.4...2.5, onEditingChanged: { editing in
                        if !editing { prefs.persist() }
                    })
                }
                Toggle("Momentum", isOn: binding(\.swipe.momentum))
                Toggle("Invert direction (swipe and scroll)", isOn: binding(\.swipe.invertDirection))
                swipeStatus
            }
            Toggle("Scroll with a modifier key and two-finger scroll", isOn: binding(\.scrollModifierEnabled))
            if prefs.config.strip.scrollModifierEnabled {
                Picker("Modifier", selection: binding(\.scrollModifier)) {
                    ForEach(Self.modifierChoices, id: \.self) { choice in
                        Text(Self.modifierLabel(choice)).tag(choice)
                    }
                }
            }
        }
    }

    private var overviewSection: some View {
        Section("Window Overview") {
            Toggle("Open the overview with a swipe up", isOn: Binding(
                get: { prefs.config.strip.overviewGesture },
                set: {
                    prefs.config.strip.overviewGesture = $0
                    prefs.persist()
                    refreshConflicts()
                }
            ))
            Hint("Zooms out to show each display's strip as it is, with live previews. Swipe or use the arrow keys to move along it, ⌘-arrows or dragging to reorder, 1–9 to jump to a window, and click or Return to go there. Type to filter by window title or app name (Esc clears the filter first). ⌘W or the × on a card closes that window. Drag a card to the edge to pan a long row. Swipe down or press Esc to close. Previews need Screen Recording permission.")
            if prefs.config.strip.overviewGesture {
                if !verticalConflicts.isEmpty {
                    ForEach(verticalConflicts, id: \.self) { Callout(text: $0) }
                    Hint("Turn Mission Control's swipe off in System Settings → Trackpad → More Gestures. macOS does not let apps cancel its own gestures.")
                    Button("Open Trackpad Settings") { TrackpadSettings.openTrackpadSettings() }
                }
                if let failure = StripController.current?.swipeFailure {
                    Callout(text: "The swipe is unavailable: \(failure) Use the shortcut instead.")
                }
            }
        }
    }

    private var displaysSection: some View {
        Section("Displays") {
            ForEach(StripDisplays.connected) { display in
                Toggle(display.name, isOn: Binding(
                    get: { !prefs.config.strip.disabledDisplays.contains(display.id) },
                    set: { enabled in
                        prefs.config.strip.disabledDisplays.removeAll { $0 == display.id }
                        if !enabled { prefs.config.strip.disabledDisplays.append(display.id) }
                        prefs.persist()
                    }
                ))
            }
            Hint("Windows on a display where the strip is off keep behaving normally.")
        }
    }

    private var excludedAppsSection: some View {
        Section("Excluded Apps") {
            if prefs.config.strip.excludedBundleIds.isEmpty {
                EmptyRow("No excluded apps. Excluded apps keep their windows off the strip.")
            }
            ForEach(prefs.config.strip.excludedBundleIds, id: \.self) { bundleId in
                let app = AppIdentity(bundleID: bundleId)
                HStack(spacing: 10) {
                    AppIconView(icon: app.icon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name)
                        if app.name != bundleId {
                            Text(bundleId).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        prefs.config.strip.excludedBundleIds.removeAll { $0 == bundleId }
                        prefs.persist()
                    } label: {
                        Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Remove from the list")
                }
            }
            HStack {
                Button("Choose App…") {
                    if let id = chooseApplicationBundleID() { addExcludedApp(id) }
                }
                Spacer()
                TextField("or type a bundle ID", text: $newExcludedApp)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit { addExcludedApp(newExcludedApp); newExcludedApp = "" }
                Button("Add") {
                    addExcludedApp(newExcludedApp)
                    newExcludedApp = ""
                }
                .disabled(newExcludedApp.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func addExcludedApp(_ bundleId: String) {
        let trimmed = bundleId.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !prefs.config.strip.excludedBundleIds.contains(trimmed) else { return }
        prefs.config.strip.excludedBundleIds.append(trimmed)
        prefs.persist()
    }

    // MARK: - Pieces

    @ViewBuilder
    private var swipeStatus: some View {
        if let failure = StripController.current?.swipeFailure {
            Callout(text: "Swipe is unavailable: \(failure) Modifier-scroll still works.")
        }
        if !conflicts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(conflicts, id: \.self) { Callout(text: $0) }
                Hint("macOS reacts to the same gesture as well. Change it in System Settings → Trackpad → More Gestures, or switch the finger count above.")
                HStack {
                    Button("Open Trackpad Settings") { TrackpadSettings.openTrackpadSettings() }
                    Button("Check Again", action: refreshConflicts)
                }
            }
        } else {
            Label("No conflicting system gesture found for this finger count.", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var widthChoices: [Double] {
        var values = prefs.config.strip.widthPresets
        if !values.contains(prefs.config.strip.newWindowWidth) { values.append(prefs.config.strip.newWindowWidth) }
        return values.sorted()
    }

    private var fingerBinding: Binding<Int> {
        Binding(
            get: { prefs.config.strip.swipe.fingerCount },
            set: {
                prefs.config.strip.swipe.fingerCount = $0
                prefs.persist()
                refreshConflicts()
            }
        )
    }

    private func refreshConflicts() {
        conflicts = TrackpadSettings.conflicts(fingerCount: prefs.config.strip.swipe.fingerCount)
        verticalConflicts = TrackpadSettings.conflicts(fingerCount: prefs.config.strip.swipe.fingerCount, vertical: true)
            .filter { $0.contains("Mission Control") }
    }

    /// A binding into the strip config that saves on every change.
    private func binding<T>(_ keyPath: WritableKeyPath<StripConfig, T>) -> Binding<T> {
        Binding(
            get: { prefs.config.strip[keyPath: keyPath] },
            set: {
                prefs.config.strip[keyPath: keyPath] = $0
                prefs.persist()
            }
        )
    }
}
