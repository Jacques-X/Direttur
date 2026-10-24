import SwiftUI
import AppKit

struct StripSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @State private var editingAction: StripAction?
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
        Form {
            Section("Module") {
                Toggle("Enable window strip", isOn: binding(\.enabled))
                Text("Windows sit side by side on one strip per display. New windows open beside the focused one, and the screen scrolls along the strip.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Shortcuts") {
                ForEach(StripAction.allCases, id: \.self) { action in
                    shortcutRow(action)
                }
                Button("Restore Defaults") {
                    prefs.config.strip.shortcuts = StripShortcut.defaults
                    prefs.persist()
                }
            }

            Section("Layout") {
                Toggle("Give every window its own full-width screen", isOn: binding(\.screenPerWindow))
                Text("Like full-screen apps side by side: no gaps between windows, and each window can be resized to anything inside its screen.")
                    .font(.caption).foregroundStyle(.secondary)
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

            Section("Window Overview") {
                Toggle("Open the overview with a swipe up", isOn: Binding(
                    get: { prefs.config.strip.overviewGesture },
                    set: {
                        prefs.config.strip.overviewGesture = $0
                        prefs.persist()
                        refreshConflicts()
                    }
                ))
                Text("Shows this display's windows on a rotating ring with live previews. Swipe sideways, scroll or use the arrow keys to rotate, drag a window to reorder, click to jump to it. Swipe down or press Esc to close. Previews need Screen Recording permission.")
                    .font(.caption).foregroundStyle(.secondary)
                if prefs.config.strip.overviewGesture {
                    ForEach(verticalConflicts, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
                    if !verticalConflicts.isEmpty {
                        Text("Turn Mission Control's swipe off in System Settings → Trackpad → More Gestures. macOS does not let apps cancel its own gestures.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Open Trackpad Settings") { TrackpadSettings.openTrackpadSettings() }
                    }
                    if let failure = StripController.current?.swipeFailure {
                        Text("The swipe is unavailable: \(failure) Use the shortcut instead.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }

            Section("Swipe & Scroll") {
                Toggle("Scroll the strip with a trackpad swipe", isOn: binding(\.swipe.enabled))
                if prefs.config.strip.swipe.enabled {
                    Picker("Fingers", selection: fingerBinding) {
                        Text("Three").tag(3)
                        Text("Four").tag(4)
                    }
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
                Toggle("Scroll the strip with a modifier key + two-finger scroll",
                       isOn: binding(\.scrollModifierEnabled))
                if prefs.config.strip.scrollModifierEnabled {
                    Picker("Modifier", selection: binding(\.scrollModifier)) {
                        ForEach(Self.modifierChoices, id: \.self) { choice in
                            Text(Self.modifierLabel(choice)).tag(choice)
                        }
                    }
                }
            }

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
                Text("Windows on a display where the strip is off keep behaving normally.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Excluded Apps") {
                ForEach(prefs.config.strip.excludedBundleIds, id: \.self) { bundleId in
                    HStack {
                        Text(bundleId).font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("Remove") {
                            prefs.config.strip.excludedBundleIds.removeAll { $0 == bundleId }
                            prefs.persist()
                        }
                    }
                }
                HStack {
                    TextField("Bundle ID, e.g. com.apple.Safari", text: $newExcludedApp)
                    Button("Add") {
                        let trimmed = newExcludedApp.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty, !prefs.config.strip.excludedBundleIds.contains(trimmed) else { return }
                        prefs.config.strip.excludedBundleIds.append(trimmed)
                        prefs.persist()
                        newExcludedApp = ""
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .onAppear(perform: refreshConflicts)
    }

    // MARK: - Pieces

    @ViewBuilder
    private var swipeStatus: some View {
        if let failure = StripController.current?.swipeFailure {
            Text("Swipe is unavailable: \(failure) Modifier-scroll still works.")
                .font(.caption).foregroundStyle(.orange)
        }
        if !conflicts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(conflicts, id: \.self) { Text($0).font(.caption) }
                Text("macOS reacts to the same gesture as well. Change it in System Settings → Trackpad → More Gestures, or switch the finger count above.")
                    .font(.caption)
                HStack {
                    Button("Open Trackpad Settings") { TrackpadSettings.openTrackpadSettings() }
                    Button("Check Again", action: refreshConflicts)
                }
            }
            .foregroundStyle(.orange)
        } else {
            Text("No conflicting system gesture found for this finger count.")
                .font(.caption).foregroundStyle(.secondary)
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

    @ViewBuilder
    private func shortcutRow(_ action: StripAction) -> some View {
        let shortcut = prefs.config.strip.shortcuts.first { $0.action == action }
        HStack {
            Text(action.displayName)
            Spacer()
            if editingAction == action {
                KeyRecorderView(combo: Binding(
                    get: { shortcut?.combo },
                    set: { newCombo in
                        defer { editingAction = nil }
                        guard let newCombo, let keyName = KeyCodes.name(for: newCombo.keyCode) else { return }
                        save(StripShortcut(action: action, key: keyName, modifiers: newCombo.flags.modifierStrings))
                    }
                ), automaticallyStart: true)
                .frame(width: 120, height: 24)
            } else {
                if let shortcut {
                    Text(display(shortcut)).font(.system(.body, design: .monospaced))
                    Button("Clear") {
                        prefs.config.strip.shortcuts.removeAll { $0.action == action }
                        prefs.persist()
                    }
                } else {
                    Text("Not set").foregroundStyle(.secondary)
                }
                Button("Record") { editingAction = action }
            }
        }
    }

    private func save(_ shortcut: StripShortcut) {
        prefs.config.strip.shortcuts.removeAll { $0.action == shortcut.action }
        prefs.config.strip.shortcuts.append(shortcut)
        prefs.persist()
    }

    private func display(_ shortcut: StripShortcut) -> String {
        guard let code = KeyCodes.code(for: shortcut.key) else { return shortcut.key }
        return KeyCodes.displayName(for: shortcut.modifiers) + KeyCodes.displayName(for: code)
    }
}
