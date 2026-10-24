import SwiftUI

struct WindowSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @ObservedObject private var mover = WindowMover.shared
    @State private var editingAction: WindowAction?
    @State private var pendingShortcut: WindowShortcut?
    @State private var conflictingAction: WindowAction?
    @State private var conflictDetails = ""

    var body: some View {
        Form {
            if let error = mover.errorMessage {
                Section("Last Window Action") { Text(error).foregroundStyle(.orange) }
            }
            Section("Module") {
                Toggle("Enable window management", isOn: Binding(
                    get: { prefs.config.windows.enabled },
                    set: { prefs.config.windows.enabled = $0; prefs.persist() }
                ))
            }

            Section("Shortcuts") {
                ForEach(WindowAction.allCases, id: \.self) { action in
                    shortcutRow(action: action)
                }
                Button("Restore Rectangle Defaults") {
                    prefs.config.windows.shortcuts = WindowShortcut.rectangleDefaults
                    prefs.persist()
                }
            }

            Section("Options") {
                Toggle("Snap windows when dragged to screen edges", isOn: Binding(
                    get: { prefs.config.windows.snapToEdges.enabled },
                    set: { prefs.config.windows.snapToEdges.enabled = $0; prefs.persist() }
                ))
                HStack {
                    Text("Undo history depth")
                    Spacer()
                    Stepper("\(prefs.config.windows.undoHistoryDepth)",
                            value: Binding(
                                get: { prefs.config.windows.undoHistoryDepth },
                                set: { prefs.config.windows.undoHistoryDepth = $0; prefs.persist() }
                            ),
                            in: 1...20)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .alert("Review Shortcut Assignment", isPresented: Binding(
            get: { pendingShortcut != nil },
            set: { if !$0 { conflictingAction = nil; pendingShortcut = nil } }
        )) {
            Button("Cancel", role: .cancel) {}
            Button(conflictingAction == nil ? "Save Anyway" : "Replace") { applyPendingShortcut() }
        } message: {
            Text(conflictDetails)
        }
    }

    @ViewBuilder
    private func shortcutRow(action: WindowAction) -> some View {
        let shortcut = prefs.config.windows.shortcuts.first { $0.action == action }
        HStack {
            Text(action.displayName)
            Spacer()
            if editingAction == action {
                KeyRecorderView(combo: Binding(
                    get: { shortcut.flatMap { HotkeyParser.Combo(key: $0.key, modifiers: $0.modifiers) } },
                    set: { newCombo in
                        guard let newCombo else { editingAction = nil; return }
                        guard let keyName = KeyCodes.name(for: newCombo.keyCode) else { return }
                        save(WindowShortcut(action: action, key: keyName, modifiers: newCombo.flags.modifierStrings))
                        editingAction = nil
                    }
                ), automaticallyStart: true)
                .frame(width: 120, height: 24)
            } else {
                if let shortcut {
                    Text(displayShortcut(shortcut))
                        .font(.system(.body, design: .monospaced))
                    Button("Clear") {
                        prefs.config.windows.shortcuts.removeAll { $0.action == action }
                        prefs.persist()
                    }
                } else {
                    Text("Not set").foregroundStyle(.secondary)
                }
                Button("Record") { editingAction = action }
            }
        }
    }

    private func save(_ shortcut: WindowShortcut) {
        let conflict = prefs.config.windows.shortcuts.first {
            $0.action != shortcut.action && $0.keyCode == shortcut.keyCode && $0.cgFlags == shortcut.cgFlags
        }
        var candidate = prefs.config
        candidate.windows.shortcuts.removeAll { $0.action == shortcut.action }
        candidate.windows.shortcuts.append(shortcut)
        let warnings = candidate.inputWarnings
        if conflict != nil || !warnings.isEmpty {
            conflictingAction = conflict?.action
            conflictDetails = (conflict.map { "This shortcut is assigned to \($0.action.displayName). Saving will replace it.\n\n" } ?? "") + warnings.joined(separator: "\n\n")
            pendingShortcut = shortcut
        } else { apply(shortcut) }
    }

    private func applyPendingShortcut() {
        guard let pendingShortcut else { return }
        prefs.config.windows.shortcuts.removeAll {
            $0.action != pendingShortcut.action && $0.keyCode == pendingShortcut.keyCode && $0.cgFlags == pendingShortcut.cgFlags
        }
        apply(pendingShortcut)
        self.pendingShortcut = nil
        conflictingAction = nil
    }

    private func apply(_ shortcut: WindowShortcut) {
        prefs.config.windows.shortcuts.removeAll { $0.action == shortcut.action }
        prefs.config.windows.shortcuts.append(shortcut)
        prefs.persist()
    }

    private func displayShortcut(_ shortcut: WindowShortcut) -> String {
        guard let code = KeyCodes.code(for: shortcut.key) else { return shortcut.key }
        return KeyCodes.displayName(for: shortcut.modifiers) + KeyCodes.displayName(for: code)
    }
}
