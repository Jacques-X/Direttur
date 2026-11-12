import SwiftUI

struct OnboardingView: View {

    @EnvironmentObject var permissions: PermissionsManager
    @State private var showMigration = false
    let onComplete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Title
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                Text("Welcome to Conductor")
                    .font(.largeTitle.bold())
                Text("Two permissions are required before Conductor can remap keys and manage windows.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 400)
            }
            .padding(.top, 40)
            .padding(.bottom, 32)

            // Permission rows
            VStack(spacing: 16) {
                permissionRow(
                    icon: "hand.raised",
                    title: "Accessibility",
                    detail: "Required to move and resize windows.",
                    granted: permissions.hasAccessibility,
                    requestAction: { permissions.requestAccessibility() },
                    settingsAction: { permissions.openAccessibilitySettings() }
                )
                permissionRow(
                    icon: "keyboard",
                    title: "Input Monitoring",
                    detail: "Required to intercept key and mouse events.",
                    granted: permissions.hasInputMonitoring,
                    requestAction: { permissions.requestInputMonitoring() },
                    settingsAction: { permissions.openInputMonitoringSettings() }
                )
            }
            .padding(.horizontal, 48)

            Spacer(minLength: 32)

            // Continue button
            Button(action: continueSetup) {
                Text(permissions.allGranted ? "Continue" : "Continue to Settings")
                    .frame(width: 140)
            }
            .buttonStyle(.borderedProminent)
            if !permissions.allGranted {
                Text("You can finish setup now. Conductor will activate features when macOS reports both permissions as granted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                    .padding(.top, 4)
                Button("Relaunch Conductor") {
                    permissions.relaunch()
                }
                .buttonStyle(.link)
            }
            Button("Refresh Permissions") {
                permissions.checkAll()
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .frame(width: 520, height: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showMigration, onDismiss: onComplete) {
            MigrationView()
        }
        .onAppear { permissions.startPolling() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.checkAll()
        }
    }

    @ViewBuilder
    private func permissionRow(
        icon: String,
        title: String,
        detail: String,
        granted: Bool,
        requestAction: @escaping () -> Void,
        settingsAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(granted ? Color.green.opacity(0.15) : Color.secondary.opacity(0.1))
                    .frame(width: 44, height: 44)
                Image(systemName: granted ? "checkmark" : icon)
                    .foregroundStyle(granted ? .green : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }

            Spacer()

            if !granted {
                VStack(alignment: .trailing, spacing: 4) {
                    Button("Request Access", action: requestAction)
                        .buttonStyle(.bordered)
                    Button("System Settings", action: settingsAction)
                        .buttonStyle(.link)
                }
            } else {
                Text("Granted")
                    .foregroundStyle(.green)
                    .font(.caption.bold())
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func continueSetup() {
        permissions.checkAll()

        if permissions.allGranted {
            NotificationCenter.default.post(name: .permissionsAllGranted, object: nil)
        }

        // Check if any existing configs can be imported
        let sources = MigrationCoordinator.detectAvailableImports()
        if !sources.isEmpty {
            showMigration = true
        } else {
            onComplete()
        }
    }
}
