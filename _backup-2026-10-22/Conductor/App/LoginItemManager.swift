import ServiceManagement
import Combine

@MainActor
final class LoginItemManager: ObservableObject {
    static let shared = LoginItemManager()
    @Published private(set) var errorMessage: String?
    private let register: () throws -> Void
    private let unregister: () throws -> Void
    private let status: () -> SMAppService.Status

    init(register: @escaping () throws -> Void = { try SMAppService.mainApp.register() },
         unregister: @escaping () throws -> Void = { try SMAppService.mainApp.unregister() },
         status: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status }) {
        self.register = register
        self.unregister = unregister
        self.status = status
    }

    func setEnabled(_ enabled: Bool) {
        errorMessage = nil
        do {
            if enabled { try register() }
            else { try unregister() }
            if enabled && status() == .requiresApproval {
                errorMessage = "Allow Conductor under System Settings → General → Login Items."
            }
        } catch {
            errorMessage = "Could not update launch at login: \(error.localizedDescription)"
        }
    }

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
}
