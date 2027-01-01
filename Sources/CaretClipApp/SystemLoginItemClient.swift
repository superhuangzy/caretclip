import AppKit
import CaretClipCore
import ServiceManagement

@Observable @MainActor
final class SystemLoginItemClient: LoginItemClient {
    private(set) var status: LoginItemStatus = .notRegistered
    let launchedAsLoginItem: Bool
    private let installedInApplications: Bool

    init() {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == kAEOpenApplication &&
            event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        installedInApplications = Self.isInstalledInApplications(bundleURL: Bundle.main.bundleURL)
        refresh()
    }

    func refresh() {
        status = Self.resolveStatus(serviceStatus: SMAppService.mainApp.status, installedInApplications: installedInApplications)
    }

    static func isInstalledInApplications(bundleURL: URL) -> Bool {
        let values = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeIsEjectableKey, .volumeIsRemovableKey])
        let ephemeral = values?.volumeIsReadOnly == true || values?.volumeIsEjectable == true || values?.volumeIsRemovable == true
        let directories = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return isInstalledInApplications(bundleURL: bundleURL, applicationDirectories: directories, isEphemeralVolume: ephemeral)
    }

    static func isInstalledInApplications(bundleURL: URL, applicationDirectories: [URL], isEphemeralVolume: Bool) -> Bool {
        guard !isEphemeralVolume else { return false }
        let rawPath = bundleURL.standardizedFileURL.path
        let resolvedPath = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard !rawPath.contains("/AppTranslocation/"), !resolvedPath.contains("/AppTranslocation/") else { return false }
        return applicationDirectories.contains { directory in
            let base = directory.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = base.hasSuffix("/") ? base : base + "/"
            return resolvedPath.hasPrefix(prefix)
        }
    }

    static func resolveStatus(serviceStatus: SMAppService.Status, installedInApplications: Bool) -> LoginItemStatus {
        switch serviceStatus {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: installedInApplications ? .notRegistered : .notFound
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
