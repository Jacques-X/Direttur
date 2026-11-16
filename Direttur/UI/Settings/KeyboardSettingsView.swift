import SwiftUI
import AppKit
import XToolsKit

/// The keyboard part of the Input pane: the module switch and keyboard cleaning. Remaps and
/// tap-or-hold rules are in the shortcut list.
struct KeyboardSettingsView: View {
    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var cleaningMode: KeyboardCleaningMode
    @ObservedObject private var bus = EventBus.shared

    var body: some View {
        ModuleSwitchSection(module: .keyboard,
                            detail: "Runs your key remaps, tap-or-hold rules and key sequences.")
        cleaningSection
    }

    // MARK: - Cleaning

    private var cleaningSection: some View {
        Section("Keyboard Cleaning") {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(cleaningMode.isActive ? "Keyboard locked — \(max(0, Int(ceil((cleaningMode.endsAt ?? context.date).timeIntervalSince(context.date)))))s remaining" : "Keyboard available")
                    }
                    Hint("Locks every key for 30 seconds so you can wipe the keyboard. Emergency exit: Ctrl Option Command Esc.")
                }
                Spacer()
                Button(cleaningMode.isActive ? "Unlock Now" : "Lock for Cleaning") {
                    if cleaningMode.isActive { cleaningMode.stop() }
                    else { cleaningMode.start() }
                }.disabled(!bus.isRunning && !cleaningMode.isActive)
            }
        }
    }
}

extension KeySpec {
    var displayString: String {
        KeyCodes.displayName(for: modifiers) + (KeyCodes.code(for: key).map { KeyCodes.displayName(for: $0) } ?? key)
    }
}
