import AppKit
import SwiftUI
import XToolsKit

@main
struct DiretturApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // Direttur was called Conductor. Bring its settings, shelf and strip state across once,
        // before PreferencesStore reads ~/.config/direttur/config.json.
        guard NSClassFromString("XCTestCase") == nil else { return }
        let report = LegacyMigration.run([
            .move(from: LegacyMigration.config("conductor"), to: LegacyMigration.config("direttur")),
            .move(from: LegacyMigration.applicationSupport.appendingPathComponent("Conductor", isDirectory: true),
                  to: LegacyMigration.applicationSupport.appendingPathComponent("Direttur", isDirectory: true)),
            .defaults(fromDomain: "com.conductor.Conductor"),
        ])
        for problem in report.problems { Log.migration.error("\(problem, privacy: .public)") }
    }

    var body: some Scene {
        Settings {
            AppSettingsRootView()
                .environmentObject(PreferencesStore.shared)
                .environmentObject(PermissionsManager.shared)
                .environmentObject(KeyboardCleaningMode.shared)
        }
    }
}
