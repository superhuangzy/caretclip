import AppKit
import CaretClipCore

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchInterval: ClipInterval.Token? = ClipInterval.coldLaunch.begin()
    private let startedAt = Date()
    private let launch = AppLaunch()
    private var instanceLock: FileHandle?
    private var container: AppContainer?
    private var statusBar: StatusBarController?
    private var openingSettings = false
    private var ready = false
    private var terminating = false

    public static func run() {
        let delegate = AppDelegate()
        let app = NSApplication.shared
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
            defer { endLaunchInterval() }
            do {
                try await launch.waitForPreviousProcess()
                instanceLock = try launch.claimInstance()
                guard instanceLock != nil else {
                    NSApp.terminate(nil)
                    return
                }
                let app = try AppContainer(loginItem: loginItem, startedAt: startedAt)
                _ = QuickPanelController(app: app)
                container = app
                await app.start()
                guard !terminating else { return }
                statusBar = StatusBarController(app: app)
                ready = true
                if openingSettings {
                    app.showSettings?()
                } else if app.preferences.shouldWelcome(launchedAsLoginItem: loginItem.launchedAsLoginItem, relaunched: launch.previousPID != nil) {
                    app.showWelcome?()
                }
                await app.warmup?.value
            } catch {
                DiagnosticCategory.storage.log.error("Could not start application")
                NSApp.terminate(nil)
            }
        }
    }

    private func endLaunchInterval() {
        launchInterval?.end()
        launchInterval = nil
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
        // Early termination can exit synchronously, before the launch task resumes.
        endLaunchInterval()
        guard let container else { return .terminateNow }
        guard !terminating else { return .terminateLater }
        terminating = true
        ready = false
        statusBar?.closeWindows()
        Task {
            do { try await container.stop() }
            catch { DiagnosticCategory.storage.log.error("History shutdown failed") }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
