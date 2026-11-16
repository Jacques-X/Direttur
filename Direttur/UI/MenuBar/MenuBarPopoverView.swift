import SwiftUI
import XToolsKit

/// The menu bar popover. From top to bottom: status and a pause button, the module tiles (Input, Strip, Shelf),
/// a few actions, then Settings and Quit.
struct MenuBarPopoverView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @EnvironmentObject var permissions: PermissionsManager
    @EnvironmentObject var cleaningMode: KeyboardCleaningMode
    @ObservedObject private var bus = EventBus.shared
    @ObservedObject private var shelf = ShelfStore.shared

    private var status: (text: String, color: Color) {
        StatusSummary.describe(permissionsGranted: permissions.allGranted,
                               isRunning: bus.isRunning, isPaused: bus.isPaused)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            banner
            moduleGrid
            Divider().padding(.horizontal, 12)
            actions
            Divider()
            footer
        }
        .frame(width: 320)
        .xtoolsStyle(Brand.app)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text("Direttur").font(.headline)
                HStack(spacing: 5) {
                    Circle().fill(status.color).frame(width: 6, height: 6)
                    Text(status.text).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                bus.togglePaused()
            } label: {
                Image(systemName: bus.isManuallyPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!bus.isRunning)
            .help(bus.isManuallyPaused ? "Resume Direttur" : "Pause Direttur")
            .accessibilityLabel(bus.isManuallyPaused ? "Resume Direttur" : "Pause Direttur")
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var banner: some View {
        if !permissions.allGranted {
            bannerView(icon: "exclamationmark.triangle.fill", color: .orange,
                       text: "Direttur needs permissions to work.", button: "Review") {
                openSettings(.general)
            }
        } else if !bus.isRunning {
            bannerView(icon: "exclamationmark.triangle.fill", color: .orange,
                       text: "Input processing stopped.", button: "Retry") {
                NotificationCenter.default.post(name: .retryPipeline, object: nil)
            }
        } else if bus.isManuallyPaused {
            bannerView(icon: "pause.circle.fill", color: .secondary,
                       text: "Paused. Every key, click and scroll passes through untouched.", button: "Resume") {
                bus.setPaused(false)
            }
        } else if let app = bus.autoPausedFor {
            bannerView(icon: "pause.circle", color: .secondary,
                       text: "Paused while \(app) is in front.", button: "Settings") {
                openSettings(.general)
            }
        }
    }

    private func bannerView(icon: String, color: Color, text: String, button: String,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(button, action: action).controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.opacity(0.14)))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Module tiles

    /// Input (Keyboard, Mouse and Windows together), Strip and Shelf, side by side.
    private var moduleGrid: some View {
        HStack(spacing: 8) {
            ForEach(SettingsView.Tab.allCases.filter { $0.isModule }) { tab in moduleTile(tab) }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private func moduleTile(_ tab: SettingsView.Tab) -> some View {
        let isOn = tab.isOn(in: prefs.config)
        ZStack(alignment: .topTrailing) {
            Button {
                withAnimation(Motion.quick) { tab.setOn(!isOn, in: &prefs.config) }
                prefs.persist()
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: tab.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isOn ? Color.white : Color.secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isOn ? AnyShapeStyle(tab.color.gradient) : AnyShapeStyle(Color.primary.opacity(0.1)))
                        )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tab.rawValue).font(.callout.weight(.semibold))
                        Text(summary(for: tab, isOn: isOn))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isOn ? tab.color.opacity(0.14) : Color.primary.opacity(0.05))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isOn ? tab.color.opacity(0.35) : Color.clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.rawValue)
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityHint("Turns the \(tab.rawValue) module on or off")

            Button {
                openSettings(tab)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(4)
            .help("Open \(tab.rawValue) settings")
            .accessibilityLabel("Open \(tab.rawValue) settings")
        }
    }

    private func summary(for tab: SettingsView.Tab, isOn: Bool) -> String {
        guard isOn else { return "Off" }
        switch tab {
        case .general:
            return ""
        case .input:
            let on = tab.modules.filter { prefs.config[keyPath: $0.enabledKeyPath] }
            let names = Set(on.map { $0.rawValue.lowercased() })
            let count = prefs.config.bindings.filter { $0.enabled && names.contains($0.module.rawValue) }.count
            let shortcuts = count == 1 ? "1 shortcut" : "\(count) shortcuts"
            return on.count == tab.modules.count ? shortcuts : "\(on.count) of \(tab.modules.count) on"
        case .strip:
            return prefs.config.strip.screenPerWindow ? "Full width" : "Tiled"
        case .shelf:
            let count = shelf.items.count
            return count == 0 ? "Empty" : (count == 1 ? "1 item" : "\(count) items")
        }
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 0) {
            actionRow(cleaningMode.isActive ? "Unlock Keyboard" : "Clean Keyboard",
                      icon: cleaningMode.isActive ? "lock.open" : "lock",
                      detail: cleaningMode.isActive ? nil : "locks for 30 s",
                      action: toggleKeyboardCleaningMode)
                .disabled(!bus.isRunning && !cleaningMode.isActive)

            actionRow("Grab Text", icon: "text.viewfinder", detail: "from the screen", action: grabText)

            actionRow("Gather Off-Screen Windows", icon: "macwindow.on.rectangle", action: gatherWindows)
                .disabled(!permissions.hasAccessibility)
        }
        .padding(6)
    }

    private func actionRow(_ title: String, icon: String, detail: String? = nil, shortcut: String? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                Text(title)
                Spacer()
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if let shortcut { KeyCaps(display: shortcut) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .hoverHighlight()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Button {
                openSettings(.general)
            } label: {
                Label("Settings…", systemImage: "gearshape")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .hoverHighlight()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                NSApp.terminate(nil)
            } label: {
                HStack(spacing: 6) {
                    Text("Quit")
                    Text("⌘Q").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .hoverHighlight()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: - Actions

    private func grabText() {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        // Let the popover go away first so it isn't in the picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { TextGrabber.grabFromScreen() }
    }

    private func gatherWindows() {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        // The strip parks its own scrolled-out windows off-screen on purpose; leave those alone.
        WindowRescue.gatherOffscreenWindows { StripController.current?.isManaged(windowKey: $0) == true }
    }

    private func openSettings(_ tab: SettingsView.Tab) {
        NotificationCenter.default.post(name: .closeMenuBarPopover, object: nil)
        SettingsWindowController.shared.show(tab: tab)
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
