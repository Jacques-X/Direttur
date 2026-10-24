import SwiftUI

@main
struct ConductorApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            AppSettingsRootView()
                .environmentObject(PreferencesStore.shared)
                .environmentObject(PermissionsManager.shared)
                .environmentObject(KeyboardCleaningMode.shared)
        }
    }
}
