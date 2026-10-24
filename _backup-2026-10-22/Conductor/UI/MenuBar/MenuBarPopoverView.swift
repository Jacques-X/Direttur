import SwiftUI

struct MenuBarPopoverView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @EnvironmentObject var cleaningMode: KeyboardCleaningMode
    @ObservedObject private var bus = EventBus.shared

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Conductor")
                    .font(.headline)
                Spacer()
                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Open Settings")
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if !permissions.allGranted || !bus.isRunning {
                VStack(alignment: .leading, spacing: 6) {
                    Text(!permissions.allGranted ? "Permission required" : "Input processing failed")
                        .foregroundStyle(.orange)
                    Button(!permissions.allGranted ? "Review Permissions…" : "Retry") {
                        if !permissions.allGranted { openSettings() }
                        else { NotificationCenter.default.post(name: .retryPipeline, object: nil) }
                    }
                }.padding(12)
                Divider()
            }

            Button(action: toggleKeyboardCleaningMode) {
                HStack(spacing: 10) {
                    Image(systemName: cleaningMode.isActive ? "keyboard.badge.ellipsis.fill" : "keyboard.badge.ellipsis")
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cleaningMode.isActive ? "Keyboard locked" : "Clean Keyboard")
                            .font(.body)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(cleaningMode.isActive ? "Unlocks in \(max(0, Int(ceil((cleaningMode.endsAt ?? context.date).timeIntervalSince(context.date)))))s" : "Locks for 30 seconds")
                        }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: cleaningMode.isActive ? "lock.open" : "lock")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!bus.isRunning && !cleaningMode.isActive)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)

            Divider()

            // Module status rows
            VStack(spacing: 0) {
                moduleRow(
                    icon: "keyboard",
                    label: "Keyboard",
                    detail: prefs.config.keyboard.currentProfile?.name ?? "—",
                    enabled: $prefs.config.keyboard.enabled
                )
                Divider().padding(.leading, 44)

                moduleRow(
                    icon: "rectangle.3.group",
                    label: "Windows",
                    detail: "\(prefs.config.windows.shortcuts.count) shortcuts",
                    enabled: $prefs.config.windows.enabled
                )
                Divider().padding(.leading, 44)

                moduleRow(
                    icon: "cursorarrow",
                    label: "Mouse",
                    detail: prefs.config.mouse.smoothScrolling.enabled ? "Smooth scroll on" : "Smooth scroll off",
                    enabled: $prefs.config.mouse.enabled
                )
            }

            Divider()

            // Footer buttons
            HStack {
                Button("Open Settings…", action: openSettings)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .onChange(of: prefs.config.keyboard.enabled) { _ in prefs.persist() }
        .onChange(of: prefs.config.windows.enabled)  { _ in prefs.persist() }
        .onChange(of: prefs.config.mouse.enabled)    { _ in prefs.persist() }
    }

    @ViewBuilder
    private func moduleRow(icon: String, label: String, detail: String, enabled: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(enabled.wrappedValue && bus.isRunning && permissions.allGranted ? .green : .secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.body)
                Text(!enabled.wrappedValue ? "Paused" : (!permissions.allGranted ? "Permission required" : (!bus.isRunning ? "Unavailable" : detail))).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(label, isOn: enabled).toggleStyle(.switch).labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func openSettings() {
        SettingsWindowController.shared.show()
    }

    private func toggleKeyboardCleaningMode() {
        if cleaningMode.isActive {
            cleaningMode.stop()
        } else {
            cleaningMode.start()
        }
    }
}
