import SwiftUI

/// The menu bar popover: a compact menu. Status at the top, module switches, a few actions, then Settings and Quit.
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
            } else if bus.isPaused {
                pausedBanner
            }

            Divider()
            VStack(spacing: 0) {
                moduleToggle("Keyboard", icon: "keyboard", isOn: \.keyboard.enabled)
                moduleToggle("Windows", icon: "rectangle.3.group", isOn: \.windows.enabled)
                moduleToggle("Strip", icon: "rectangle.split.3x1", isOn: \.strip.enabled)
                moduleToggle("Mouse", icon: "cursorarrow", isOn: \.mouse.enabled)
            }
            .padding(.vertical, 4)

            if prefs.config.strip.enabled {
                Divider()
                HStack(spacing: 8) {
                    actionButton("Overview", icon: "circle.hexagongrid") { runStripAction(.toggleOverview) }
                    actionButton("Pin Window", icon: "pin") { runStripAction(.togglePin) }
                    actionButton("Show Pinned", icon: "pin.fill") { runStripAction(.recallPinned) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Divider()

            menuRow(bus.isPaused ? "Resume Conductor" : "Pause Conductor",
                    icon: bus.isPaused ? "play.circle" : "pause.circle",
                    detail: pauseShortcutText) {
                bus.togglePaused()
            }
            .disabled(!bus.isRunning)

            menuRow("Gather Off-Screen Windows", icon: "macwindow.on.rectangle", action: gatherWindows)
                .disabled(!permissions.hasAccessibility)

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
        .frame(width: 280)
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
        if bus.isPaused { return "Paused" }
        return "Active"
    }

    private var pauseShortcutText: String? {
        prefs.config.general.pauseShortcut.map { HotkeyParser.Combo(keySpec: $0).displayString }
    }

    private var pausedBanner: some View {
        HStack {
            Text("Paused. Remaps, shortcuts and mouse actions are off.")
                .font(.caption)
            Spacer()
            Button("Resume") { bus.setPaused(false) }
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.15))
    }

    private func moduleToggle(_ title: String, icon: String, isOn keyPath: WritableKeyPath<ConductorConfig, Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
            Text(title)
            Spacer()
            Toggle(title, isOn: Binding(
                get: { prefs.config[keyPath: keyPath] },
                set: { value in
                    prefs.config[keyPath: keyPath] = value
                    prefs.persist()
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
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
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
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

    private func gatherWindows() {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        // The strip parks its own scrolled-out windows off-screen on purpose; leave those alone.
        WindowRescue.gatherOffscreenWindows { StripController.current?.isManaged(windowKey: $0) == true }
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
