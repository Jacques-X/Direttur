import SwiftUI
import AppKit

struct GeneralSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @ObservedObject private var login = LoginItemManager.shared
    @ObservedObject private var bus = EventBus.shared
    @State private var recordingPauseShortcut = false

    var body: some View {
        Form {
            Section("Status") {
                Text(!bus.isRunning ? "Input processing is stopped"
                     : bus.isPaused ? "Input processing is paused" : "Input processing is active")
                if let error = bus.failureMessage { Text(error).foregroundStyle(.orange) }
                Button("Retry Input Processing") {
                    NotificationCenter.default.post(name: .retryPipeline, object: nil)
                }
            }
            Section("Permissions") {
                permissionRow(
                    title: "Accessibility",
                    granted: permissions.hasAccessibility,
                    requestAction: permissions.requestAccessibility,
                    settingsAction: permissions.openAccessibilitySettings
                )
                permissionRow(
                    title: "Input Monitoring",
                    granted: permissions.hasInputMonitoring,
                    requestAction: permissions.requestInputMonitoring,
                    settingsAction: permissions.openInputMonitoringSettings
                )
                Text("Conductor activates its event pipeline automatically when macOS reports both permissions as granted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if permissions.inputMonitoringDetectedByEventTap {
                    Text("Input Monitoring is available. macOS preflight was stale, so Conductor verified access with a live event-tap check.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Relaunch Conductor") {
                    permissions.relaunch()
                }
            }

            Section("Pause") {
                HStack {
                    Text("Pause / resume shortcut")
                    Spacer()
                    if recordingPauseShortcut {
                        KeyRecorderView(combo: Binding(
                            get: { prefs.config.general.pauseShortcut.map(HotkeyParser.Combo.init(keySpec:)) },
                            set: { newCombo in
                                defer { recordingPauseShortcut = false }
                                guard let newCombo, !newCombo.flags.isEmpty,
                                      let keyName = KeyCodes.name(for: newCombo.keyCode) else { return }
                                prefs.config.general.pauseShortcut = KeySpec(key: keyName, modifiers: newCombo.flags.modifierStrings)
                                prefs.persist()
                            }
                        ), automaticallyStart: true)
                        .frame(width: 140, height: 24)
                    } else {
                        Text(prefs.config.general.pauseShortcut.map { HotkeyParser.Combo(keySpec: $0).displayString } ?? "None")
                            .font(.system(.body, design: .monospaced))
                        Button("Change") { recordingPauseShortcut = true }
                        if prefs.config.general.pauseShortcut != nil {
                            Button("Clear") {
                                prefs.config.general.pauseShortcut = nil
                                prefs.persist()
                            }
                        }
                    }
                }
                Text("While paused, every key, click and scroll passes through untouched until you resume. Windows on the strip stay where they are. The shortcut needs at least one modifier key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(
                    get: { prefs.config.general.launchAtLogin },
                    set: { value in
                        prefs.config.general.launchAtLogin = value
                        prefs.persist()
                    }
                ))
                if let error = login.errorMessage {
                    Text(error).foregroundStyle(.orange)
                    Button("Retry Login Registration") { login.setEnabled(prefs.config.general.launchAtLogin) }
                }
            }

            Section("Config file") {
                if let error = prefs.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                if let status = prefs.statusMessage { Text(status).font(.caption).textSelection(.enabled) }
                Text("Edits made to the file in another app are applied as soon as they are saved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Validate and Reload") { prefs.reload() }
                    Button("Restore Backup") { prefs.restoreBackup() }.disabled(!prefs.hasBackup)
                    Button("Export…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "conductor-settings.json"
                        if panel.runModal() == .OK, let url = panel.url { prefs.export(to: url) }
                    }
                }
                HStack {
                    Text(prefs.configFilePath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Reveal") {
                        NSWorkspace.shared.selectFile(prefs.configFilePath, inFileViewerRootedAtPath: "")
                    }
                    Button("Open") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: prefs.configFilePath))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        requestAction: @escaping () -> Void,
        settingsAction: @escaping () -> Void
    ) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(granted ? "Granted" : "Required")
                .foregroundStyle(granted ? .green : .orange)
            if !granted {
                Button("Request Access", action: requestAction)
                Button("System Settings", action: settingsAction)
            }
        }
    }
}
