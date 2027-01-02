import AppKit
@testable import CaretClipApp
import CaretClipCore
import os
import ServiceManagement
import Testing

@Test func menuBarAppUsesBuildSettings() throws {
    let plist = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App/Info.plist")
    let data = try Data(contentsOf: plist)
    let value = try PropertyListSerialization.propertyList(from: data, format: nil)
    let info = try #require(value as? [String: Any])
    #expect(info["LSUIElement"] as? Bool == true)
    #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
    #expect(info["CFBundleLocalizations"] as? [String] == ["en", "zh-Hans"])
    #expect(info["CFBundleIdentifier"] as? String == "$(PRODUCT_BUNDLE_IDENTIFIER)")
    #expect(info["CFBundleName"] as? String == "$(PRODUCT_NAME)")
    #expect(info["CFBundleDisplayName"] as? String == "$(PRODUCT_NAME)")
    #expect(info["CFBundleShortVersionString"] as? String == "$(MARKETING_VERSION)")
    #expect(info["CFBundleVersion"] as? String == "$(CURRENT_PROJECT_VERSION)")
    #expect(info["LSMinimumSystemVersion"] as? String == "$(MACOSX_DEPLOYMENT_TARGET)")
}

@Test func onlyAnExplicitPositivePredecessorRequestsSilentRelaunch() {
    let option = "--relaunched-from-pid"
    for arguments in [[], [option], [option, "0"], [option, "-1"], [option, "abc"]] {
        #expect(AppLaunch(arguments: arguments).previousPID == nil)
    }
    #expect(AppLaunch(arguments: ["CaretClip", option, "124"]).previousPID == 124)
}

@MainActor @Test func terminationCanReceiveAnAsyncMainActorReply() async {
    let completed = await withCheckedContinuation { continuation in
        AppLaunch.requestTermination {
            // Like AppKit after .terminateLater, pump events while waiting for the delegate's reply.
            var replied = false
            Task { @MainActor in replied = true }
            let deadline = Date.now.addingTimeInterval(3)
            while !replied, Date.now < deadline {
                _ = RunLoop.main.run(mode: .default, before: deadline)
            }
            continuation.resume(returning: replied)
        }
    }
    #expect(completed)
}

struct AdvancingClock: _Concurrency.Clock {
    typealias Duration = Swift.Duration
    let origin = ContinuousClock.now
    private let elapsed = OSAllocatedUnfairLock(initialState: Duration.zero)
    let minimumResolution = Duration.nanoseconds(1)

    var now: ContinuousClock.Instant { origin + elapsed.withLock { $0 } }
    func advance(_ duration: Duration) { elapsed.withLock { $0 += duration } }

    func sleep(until deadline: ContinuousClock.Instant, tolerance _: Duration?) async throws {
        try Task.checkCancellation()
        elapsed.withLock { $0 = max($0, deadline - origin) }
    }
}

@Test func launchWaitStopsOnExitOrAtThreeSecondsWithoutOpeningStorage() async throws {
    let launch = AppLaunch(arguments: ["CaretClip", "--relaunched-from-pid", "124"])
    let early = AdvancingClock()
    try await launch.waitForPreviousProcess(clock: early) { pid in
        #expect(pid == 124)
        return early.now < early.origin + .milliseconds(26)
    }
    #expect(early.now == early.origin + .milliseconds(50))
    let stalled = AdvancingClock()
    await #expect(throws: CocoaError(.executableLoad)) {
        try await launch.waitForPreviousProcess(clock: stalled) { _ in true }
    }
    #expect(stalled.now == stalled.origin + .seconds(3))
    let cancelled = AdvancingClock()
    let wait = Task {
        try await launch.waitForPreviousProcess(clock: cancelled) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        }
    }
    await #expect(throws: CancellationError.self) { try await wait.value }
    #expect(cancelled.now == cancelled.origin)
}

@Test func simultaneousStartsCannotOpenTheSameHistory() throws {
    let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = try #require(try AppLaunch.claimDirectory(directory))
    #expect(try AppLaunch.claimDirectory(directory) == nil)
    try first.close()
    let next = try #require(try AppLaunch.claimDirectory(directory))
    try next.close()
}

@MainActor private final class TestLoginItem: LoginItemClient {
    var status = LoginItemStatus.notRegistered
    var systemStatus = LoginItemStatus.notRegistered
    var launchedAsLoginItem = false
    var refreshCount = 0

    func refresh() {
        refreshCount += 1
        status = systemStatus
    }

    func setEnabled(_ enabled: Bool) async throws { systemStatus = enabled ? .enabled : .notRegistered }
    func openSystemSettingsLoginItems() { Issue.record("Unexpected login settings request") }
}

@MainActor private final class TestUpdates: UpdateCheckingService {
    var status = UpdateCheckStatus.idle
    let availableUpdate: AvailableUpdate? = nil
    var running = false

    func start() { running = true }
    func stop() { running = false }
    func check() async { status = .upToDate }
}

@MainActor struct AppServicesTests {
    private let updates = TestUpdates()
    private let login = TestLoginItem()

    func withApp(workspace: (any WorkspaceMonitor)? = nil, _ exercise: (AppContainer) async throws -> Void) async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
        defer { board.releaseGlobally() }
        let app = AppContainer(loginItem: login, startedAt: TestClock().now, preferences: AppPreferences(),
                               updates: updates, store: store, pasteboard: SystemPasteboardClient(board),
                               accessibility: DeniedAccess(), workspace: workspace, savePreferences: { _ in })
        try await exercise(app)
        try await store.close()
    }

    @Test func statusAndHotKeyKeepTheHostFromBeforeOpeningWorkWasQueued() async throws {
        final class Workspace: WorkspaceMonitor {
            var frontmostApplication = ClipSource.unknown
            let isLowPowerModeEnabled = false
            let isScreenAwake = true
            func observe(_: @escaping @MainActor @Sendable (WorkspaceEvent) -> Void) -> Cancellation { {} }
        }
        let workspace = Workspace()
        try await withApp(workspace: workspace) { app in
            for useHotKey in [false, true] {
                let host = ClipSource.application(bundleID: "org.editor", displayName: "Editor")
                workspace.frontmostApplication = host
                if useHotKey { app.sendPanelEvent(.hotKeyDown) } else { app.showHistory() }
                workspace.frontmostApplication = .unknown
                await app.panelEvents.pending?.value
                app.panel.handle(.currentApp)
                #expect(app.panel.source == host)
                app.panel.close()
                #expect(app.panel.host == nil && app.panel.source == nil)
            }
        }
    }

    @Test func updateControlsWorkWithAServiceThatHasNoGitHubCache() async throws {
        try await withApp { app in
            app.preferences.checkForUpdates = false
            app.preferences.checkForUpdates = true
            #expect(updates.running)
            await app.updates.check()
            #expect(app.updates.status == .upToDate)
            app.preferences.checkForUpdates = false
            #expect(!updates.running)
        }
    }

    @Test func loginStatusAndLaunchReasonDriveBothSettingsAndWelcome() async throws {
        try await withApp { app in
            for (status, enabled, canToggle) in [(LoginItemStatus.enabled, true, true), (.notRegistered, false, true),
                                                 (.requiresApproval, false, false), (.notFound, false, false)]
            {
                login.systemStatus = status
                await app.refreshAccess()
                #expect(app.loginItem.status == status)
                #expect(app.preferences.launchAtLogin == enabled)
                #expect(app.loginItem.status.canToggle == canToggle)
            }
            #expect(app.shouldWelcome(relaunched: false))
            #expect(!app.shouldWelcome(relaunched: true))
            login.launchedAsLoginItem = true
            #expect(!app.shouldWelcome(relaunched: false))
        }
    }

    @Test func installedAppTreatsInitialNotFoundAsToggleableAndBlocksEphemeralLocations() {
        let appDirs = [URL(filePath: "/Applications"), URL(filePath: "/Users/tester/Applications")]
        #expect(SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/Applications/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: false
        ))
        #expect(SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/Applications/Tools/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: false
        ))
        #expect(SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/Users/tester/Applications/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: false
        ))
        #expect(!SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/ApplicationsExtra/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: false
        ))
        #expect(!SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/Volumes/CaretClip/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: true
        ))
        #expect(!SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/Applications/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: true
        ))
        #expect(!SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/private/var/folders/xx/yy/T/AppTranslocation/UUID/d/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: false
        ))
        #expect(!SystemLoginItemClient.isInstalledInApplications(
            bundleURL: URL(filePath: "/Users/tester/Downloads/CaretClip.app"),
            applicationDirectories: appDirs, isEphemeralVolume: false
        ))

        // On macOS 15, fresh ad-hoc apps in /Applications report .notFound before first register().
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .notFound, installedInApplications: true) == .notRegistered)
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .notRegistered, installedInApplications: true) == .notRegistered)
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .enabled, installedInApplications: true) == .enabled)
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .requiresApproval, installedInApplications: true) == .requiresApproval)

        // Outside Applications (e.g. DMG, AppTranslocation, Downloads), disallow enabling while keeping disable/approval states.
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .notFound, installedInApplications: false) == .notFound)
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .notRegistered, installedInApplications: false) == .notFound)
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .enabled, installedInApplications: false) == .enabled)
        #expect(SystemLoginItemClient.resolveStatus(serviceStatus: .requiresApproval, installedInApplications: false) == .requiresApproval)
    }

    @Test func panelOpenAndFastMenuRefreshSkipSynchronousLoginItemXPC() async throws {
        try await withApp { app in
            login.refreshCount = 0
            app.refreshAccessibilitySync()
            #expect(login.refreshCount == 0)

            await app.refreshAccess(includeLoginItem: false)
            #expect(login.refreshCount == 0)

            app.showHistory()
            await app.panelEvents.pending?.value
            #expect(app.panel.isVisible)
            #expect(login.refreshCount == 0)

            await app.refreshAccess()
            #expect(login.refreshCount == 1)
        }
    }
}
