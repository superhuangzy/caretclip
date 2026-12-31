import AppKit
import CaretClipCore
import ServiceManagement

@Observable @MainActor
final class SystemLoginItemClient: LoginItemClient {
    private(set) var status: LoginItemStatus = .notRegistered
    let launchedAsLoginItem: Bool

    init() {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        refresh()
    }

    func refresh() {
        status = switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .notRegistered: .notRegistered
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func setEnabled(_ enabled: Bool) async throws {
        defer { refresh() }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try await SMAppService.mainApp.unregister()
            }
            DiagnosticCategory.loginItem.log.notice("Login item registration changed")
        } catch {
            DiagnosticCategory.loginItem.log.error("Could not change login item registration")
            throw error
        }
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
