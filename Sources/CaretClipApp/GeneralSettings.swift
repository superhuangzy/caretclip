import CaretClipCore
import SwiftUI

extension AppContainer {
    func restartForAccess() {
        Task {
            do { try await restart() }
            catch { NSAlert.showError("accessibility.restartError") }
        }
    }
}

struct GeneralSettings: View {
    let app: AppContainer

    var body: some View {
        Form {
            Section {
                LoginControl(app: app, title: "general.launchAtLogin")
            }
            Section(L10n.string("accessibility.title")) {
                AccessibilityControl(app: app)
            }
            if #available(macOS 15.4, *) {
                Section(L10n.string("clipboard.title")) {
                    switch app.clipboardAccess {
                    case .default: Text(L10n.string("clipboard.systemDefault"))
                    case .alwaysAllow: Label(L10n.string("clipboard.allowed"), systemImage: "checkmark.circle.fill")
                    case .alwaysDeny, .ask:
                        Text(L10n.string(app.clipboardAccess == .ask ? "clipboard.ask" : "clipboard.denied"))
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L10n.string("action.openSystemSettings")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct WelcomeView: View {
    let app: AppContainer
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 60, height: 60).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("welcome.title")).font(.title.bold())
                    Text(L10n.string("welcome.subtitle")).foregroundStyle(.secondary)
                }
            }
            Text(L10n.string("welcome.instructions"))
            LoginControl(app: app, title: "welcome.launchAtLogin")
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.string("welcome.accessibility")).font(.headline)
                    Text(L10n.string("welcome.permission")).foregroundStyle(.secondary)
                    AccessibilityControl(app: app, welcome: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            HStack {
                Spacer()
                Button(L10n.string("welcome.start"), action: start)
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
    }
}

private struct LoginControl: View {
    let app: AppContainer
    let title: String
    @State private var changing = false

    var body: some View {
        let status = app.loginItem.status
        Toggle(L10n.string(title), isOn: Binding(get: { status == .enabled }, set: { enabled in
            changing = true
            Task {
                defer {
                    app.refreshAccess()
                    changing = false
                }
                do { try await app.loginItem.setEnabled(enabled) }
                catch { NSAlert.showError("general.loginError") }
            }
        }))
        .disabled(changing || status == .notFound || status == .requiresApproval)
        switch status {
        case .requiresApproval:
            Text(L10n.string("general.approvalRequired"))
            Button(L10n.string("general.openLoginItems")) { app.loginItem.openSystemSettingsLoginItems() }
        case .notFound:
            Text(L10n.string("general.moveToApplications")).foregroundStyle(.secondary)
        case .enabled, .notRegistered:
            EmptyView()
        }
    }
}

private struct AccessibilityControl: View {
    let app: AppContainer
    var welcome = false
    @State private var resetting = false
    @State private var resetFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch app.access {
            case .granted:
                Label {
                    Text(L10n.string("accessibility.granted"))
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case .pendingRestart:
                Text(L10n.string("accessibility.pendingRestart"))
                Button(L10n.string("accessibility.restart")) { app.restartForAccess() }
                    .buttonStyle(.borderedProminent)
            case .staleGrantSuspected:
                Text(L10n.string("accessibility.staleGrantSuspected"))
                Button(L10n.string("accessibility.reset"), action: reset).buttonStyle(.borderedProminent)
            case .notGranted:
                if !welcome { Text(L10n.string("accessibility.notGranted")) }
                Button(L10n.string("accessibility.grant")) { app.accessibility.requestAccess() }
                    .buttonStyle(.borderedProminent)
                Button(L10n.string("accessibility.resetLink"), action: reset).buttonStyle(.link)
            }
            if resetFailed, app.access == .staleGrantSuspected || app.access == .notGranted {
                Text(L10n.string("accessibility.resetFallback")).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .disabled(resetting || app.isRestarting)
    }

    private func reset() {
        resetting = true
        resetFailed = false
        Task {
            defer {
                resetting = false
                app.refreshAccess()
            }
            do { try await app.accessibility.resetAccessibility(bundleID: AppIdentity.current.bundleID) }
            catch {
                resetFailed = true
                app.accessibility.openSettings()
            }
        }
    }
}
