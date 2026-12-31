import AppKit
import CaretClipCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let startedAt = Date()
    private let launch = AppLaunch()
    private var instanceLock: FileHandle?
    private var container: AppContainer?
    private var openingSettings = false
    private var ready = false
    private var terminating = false

    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    public func applicationDidFinishLaunching(_: Notification) {
        // Capture the open-application Apple event before leaving its delivery turn.
        let loginItem = SystemLoginItemClient()
        Task {
            do {
                try await launch.waitForPreviousProcess()
                instanceLock = try launch.claimInstance()
                guard instanceLock != nil else {
                    NSApp.terminate(nil)
                    return
                }
                let app = try AppContainer(loginItem: loginItem, startedAt: startedAt)
                container = app
                await app.start()
                guard !terminating else { return }
                ready = true
                if openingSettings {
                    app.showSettings?()
                } else if app.preferences.shouldWelcome(launchedAsLoginItem: loginItem.launchedAsLoginItem, relaunched: launch.previousPID != nil) {
                    app.showWelcome?()
                }
            } catch {
                DiagnosticCategory.storage.log.error("Could not start application")
                NSApp.terminate(nil)
            }
        }
    }

    public func applicationDidBecomeActive(_: Notification) {
        if ready { container?.refreshAccess() }
    }

    public func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        if ready {
            container?.showSettings?()
        } else if launch.previousPID == nil {
            openingSettings = true
        }
        return false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let container else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        ready = false
        Task {
            do { try await container.stop() }
            catch { DiagnosticCategory.storage.log.error("History shutdown failed") }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
