import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct GeneralSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @ObservedObject private var login = LoginItemManager.shared
    @ObservedObject private var bus = EventBus.shared

    private var status: (text: String, color: Color) {
        StatusSummary.describe(permissionsGranted: permissions.allGranted,
                               isRunning: bus.isRunning, isPaused: bus.isPaused)
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "Conductor \(version) (\(build))"
    }

    var body: some View {
        SettingsPage(title: "General",
                     subtitle: "Status, permissions, startup and your settings file.",
                     symbol: "gearshape", tint: .gray) {
            Form {
                statusSection
                permissionsSection
                pauseSection
                startupSection
                linksSection
                configSection
                Section {
                    Text(versionText).font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: - Status

    private var statusDetail: String {
        if !bus.isRunning { return "Remaps, shortcuts and mouse actions are off." }
        if bus.isManuallyPaused { return "Everything passes through untouched." }
        if let app = bus.autoPausedFor { return "Paused while \(app) is in front." }
        return "Remaps, shortcuts and mouse actions are running."
    }

    private var statusSection: some View {
        Section("Status") {
            HStack {
                StatusPill(text: status.text, color: status.color)
                Text(statusDetail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if bus.isRunning {
                    Button(bus.isManuallyPaused ? "Resume" : "Pause") { bus.togglePaused() }
                } else {
                    Button("Retry") { NotificationCenter.default.post(name: .retryPipeline, object: nil) }
                }
            }
            if let error = bus.failureMessage { Callout(text: error) }
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        Section("Permissions") {
            permissionRow(
                icon: "hand.raised",
                title: "Accessibility",
                detail: "Move and resize windows.",
                granted: permissions.hasAccessibility,
                requestAction: permissions.requestAccessibility,
                settingsAction: permissions.openAccessibilitySettings
            )
            permissionRow(
                icon: "keyboard",
                title: "Input Monitoring",
                detail: "Remap keys, mouse buttons and scrolling.",
                granted: permissions.hasInputMonitoring,
                requestAction: permissions.requestInputMonitoring,
                settingsAction: permissions.openInputMonitoringSettings
            )
            if permissions.inputMonitoringDetectedByEventTap {
                Hint("Input Monitoring is available. macOS preflight was stale, so Conductor verified access with a live event-tap check.")
            }
            HStack {
                Hint("Conductor starts working as soon as macOS reports both permissions as granted.")
                Spacer()
                Button("Relaunch Conductor") { permissions.relaunch() }
            }
        }
    }

    private func permissionRow(
        icon: String,
        title: String,
        detail: String,
        granted: Bool,
        requestAction: @escaping () -> Void,
        settingsAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark" : icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(granted ? Color.green : Color.orange)
                .frame(width: 30, height: 30)
                .background(Circle().fill((granted ? Color.green : Color.orange).opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                StatusPill(text: "Granted", color: .green)
            } else {
                Button("Request Access", action: requestAction)
                Button("System Settings", action: settingsAction)
            }
        }
    }

    // MARK: - Pause

    @ViewBuilder
    private var pauseSection: some View {
        Section("Pause") {
            ShortcutsLink(text: "Set a pause shortcut in Input › Shortcuts (Add › Pause Conductor).", filter: .other)
            Hint("While paused, every key, click and scroll passes through untouched. Windows on the strip stay where they are. The shortcut needs at least one modifier key.")
            Toggle("Show brief on-screen messages", isOn: Binding(
                get: { prefs.config.general.showToasts },
                set: { prefs.config.general.showToasts = $0; prefs.persist() }
            ))
        }
        Section("Pause While These Apps Are in Front") {
            if prefs.config.general.autoPauseBundleIds.isEmpty {
                Text("No apps").foregroundStyle(.secondary)
            }
            ForEach(prefs.config.general.autoPauseBundleIds, id: \.self) { bundleId in
                HStack {
                    Text(Self.appName(for: bundleId))
                    Spacer()
                    Text(bundleId).font(.caption).foregroundStyle(.secondary)
                    Button {
                        prefs.config.general.autoPauseBundleIds.removeAll { $0 == bundleId }
                        prefs.persist()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove")
                }
            }
            Button("Add App…") { addAutoPauseApp() }
            Hint("While one of these apps is in front, every key, click, scroll and swipe passes straight to it, as if Conductor were paused. Conductor picks up again when you switch away.")
        }
    }

    private static func appName(for bundleId: String) -> String {
        guard !bundleId.hasSuffix(".*"),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return bundleId }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func addAutoPauseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        for id in ids where !prefs.config.general.autoPauseBundleIds.contains(id) {
            prefs.config.general.autoPauseBundleIds.append(id)
        }
        prefs.persist()
    }

    // MARK: - Startup

    private var linksSection: some View {
        Section("Links") {
            Toggle("Respond to conductor:// links", isOn: Binding(
                get: { prefs.config.general.linksEnabled },
                set: { prefs.config.general.linksEnabled = $0; prefs.persist() }
            ))
            Toggle("Let links add, convert and merge files without asking", isOn: Binding(
                get: { prefs.config.general.linksMayUseFiles },
                set: { prefs.config.general.linksMayUseFiles = $0; prefs.persist() }
            ))
            .disabled(!prefs.config.general.linksEnabled)
            Toggle("Let links switch modules, pause Conductor and press keys without asking", isOn: Binding(
                get: { prefs.config.general.linksMayChangeSettings },
                set: { prefs.config.general.linksMayChangeSettings = $0; prefs.persist() }
            ))
            .disabled(!prefs.config.general.linksEnabled)
            Hint("Other apps and scripts can run Conductor's actions with links, such as conductor://window/left-half, conductor://strip/overview or conductor://grab-text (from Terminal: open \"conductor://pause\"). Use Copy Link on any row in Input › Shortcuts. Links that use files, switch modules, pause Conductor or press keys in the front app ask first, because any web page can open a link; the other two switches allow them for good. Only the route of a link is logged. No link can run commands.")
        }
    }

    private var startupSection: some View {
        Section("Startup") {
            Toggle("Launch Conductor at login", isOn: Binding(
                get: { prefs.config.general.launchAtLogin },
                set: { value in
                    prefs.config.general.launchAtLogin = value
                    prefs.persist()
                }
            ))
            if let error = login.errorMessage {
                Callout(text: error)
                Button("Retry Login Registration") { login.setEnabled(prefs.config.general.launchAtLogin) }
            }
        }
    }

    // MARK: - Config file

    private var configSection: some View {
        Section("Settings File") {
            if let error = prefs.errorMessage {
                Callout(text: error, icon: "xmark.octagon.fill", color: .red)
            }
            if let message = prefs.statusMessage {
                Callout(text: message, icon: "checkmark.circle.fill", color: .green)
            }
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
                Text(prefs.configFilePath)
                    .font(.system(.caption, design: .monospaced))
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
            HStack {
                Button("Validate and Reload") { prefs.reload() }
                Button("Restore Backup") { prefs.restoreBackup() }.disabled(!prefs.hasBackup)
                Button("Export…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "conductor-settings.json"
                    if panel.runModal() == .OK, let url = panel.url { prefs.export(to: url) }
                }
            }
            Hint("Edits made to the file in another app are applied as soon as they are saved.")
        }
    }
}
