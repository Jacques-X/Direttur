import SwiftUI

/// The menu bar popover: a compact menu. Status at the top, a couple of strip actions, then Settings and Quit.
struct MenuBarPopoverView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @EnvironmentObject var cleaningMode: KeyboardCleaningMode
    @ObservedObject private var bus = EventBus.shared

    private var isHealthy: Bool { permissions.allGranted && bus.isRunning }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            if !isHealthy {
                problemBanner
            }

            if prefs.config.strip.enabled {
                Divider()
                HStack(spacing: 8) {
                    actionButton("Overview", icon: "circle.hexagongrid") { runStripAction(.toggleOverview) }
                    actionButton("Pin Window", icon: "pin") { runStripAction(.togglePin) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Divider()

            menuRow(cleaningMode.isActive ? "Unlock Keyboard" : "Clean Keyboard",
                    icon: cleaningMode.isActive ? "lock.open" : "lock",
                    detail: cleaningMode.isActive ? nil : "30 s",
                    action: toggleKeyboardCleaningMode)
                .disabled(!bus.isRunning && !cleaningMode.isActive)

            Divider()

            menuRow("Settings…", icon: "gearshape", detail: "⌘,", action: openSettings)
            menuRow("Quit Conductor", icon: "power", detail: "⌘Q") { NSApp.terminate(nil) }
        }
        .padding(.bottom, 4)
        .frame(width: 260)
    }

    // MARK: - Pieces

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isHealthy ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text("Conductor").font(.headline)
            Spacer()
            Text(statusText).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusText: String {
        if !permissions.allGranted { return "Permission needed" }
        if !bus.isRunning { return "Not running" }
        return "Active"
    }

    private var problemBanner: some View {
        HStack {
            Text(!permissions.allGranted ? "Permissions are needed." : "Input processing stopped.")
                .font(.caption)
            Spacer()
            Button(!permissions.allGranted ? "Review" : "Retry") {
                if !permissions.allGranted { openSettings() }
                else { NotificationCenter.default.post(name: .retryPipeline, object: nil) }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.15))
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity)
        }
        .controlSize(.regular)
    }

    private func menuRow(_ title: String, icon: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
                Text(title)
                Spacer()
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func runStripAction(_ action: StripAction) {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        // Let the popover go away first so the action acts on the window you were using.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            StripController.current?.perform(action)
        }
    }

    private func openSettings() {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        SettingsWindowController.shared.show()
    }

    private func toggleKeyboardCleaningMode() {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        if cleaningMode.isActive {
            cleaningMode.stop()
        } else {
            cleaningMode.start()
        }
    }
}
