import SwiftUI
import XToolsKit

/// The windows part of the Input pane: snapping and how moves behave. The window shortcuts themselves
/// are in the shortcut list.
struct WindowSettingsView: View {

    @EnvironmentObject var prefs: PreferencesStore
    @ObservedObject private var mover = WindowMover.shared

    var body: some View {
        ModuleSwitchSection(module: .windows,
                            detail: "Snaps, resizes and moves windows.")
        Group {
            if let error = mover.errorMessage {
                Section { Callout(text: error) }
            }
            Section("Snapping and Moves") {
                Toggle("Snap windows when dragged to screen edges", isOn: Binding(
                    get: { prefs.config.windows.snapToEdges.enabled },
                    set: { prefs.config.windows.snapToEdges.enabled = $0; prefs.persist() }
                ))
                Stepper("Undo history: \(prefs.config.windows.undoHistoryDepth) moves per window",
                        value: Binding(
                            get: { prefs.config.windows.undoHistoryDepth },
                            set: { prefs.config.windows.undoHistoryDepth = $0; prefs.persistSoon() }
                        ),
                        in: 1...20)
                Toggle("Pressing a half again cycles ½ → ⅔ → ⅓", isOn: Binding(
                    get: { prefs.config.windows.cycleHalves },
                    set: { prefs.config.windows.cycleHalves = $0; prefs.persist() }
                ))
                Toggle("Then move on to the next display", isOn: Binding(
                    get: { prefs.config.windows.edgeMovesToNextDisplay },
                    set: { prefs.config.windows.edgeMovesToNextDisplay = $0; prefs.persist() }
                ))
                .disabled(!prefs.config.windows.cycleHalves)
                Toggle("Animate window moves", isOn: Binding(
                    get: { prefs.config.windows.animate },
                    set: { prefs.config.windows.animate = $0; prefs.persist() }
                ))
                Hint("Snaps, Maximize, Center and Undo glide into place. Windows jump instead when Reduce Motion is on in System Settings.")
            }
            quitOnCloseSection
        }
        .moduleContent(isOn: prefs.config.windows.enabled)
    }

    // MARK: - Quit on close

    private var quitOnCloseSection: some View {
        Section("Quit on Close") {
            Toggle("Quit apps when you close their last window", isOn: Binding(
                get: { prefs.config.windows.quitOnClose },
                set: { prefs.config.windows.quitOnClose = $0; prefs.persist() }
            ))
            Hint("Apps still ask to save changes. Minimising, hiding or keeping a window on another Space leaves the app running.")
            if prefs.config.windows.quitOnClose {
                HStack {
                    Text("Keep these apps running")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Add App…") {
                        guard let id = chooseApplicationBundleID(),
                              !prefs.config.windows.quitOnCloseExcluded.contains(id) else { return }
                        prefs.config.windows.quitOnCloseExcluded.append(id)
                        prefs.persist()
                    }
                }
                ForEach(prefs.config.windows.quitOnCloseExcluded, id: \.self) { bundleId in
                    let app = AppIdentity(bundleID: bundleId)
                    HStack(spacing: 10) {
                        AppIconView(icon: app.icon)
                        Text(app.name)
                        Spacer()
                        Button {
                            prefs.config.windows.quitOnCloseExcluded.removeAll { $0 == bundleId }
                            prefs.persist()
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Quit this app on close too")
                    }
                }
            }
        }
    }
}
