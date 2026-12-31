import AppKit
import CaretClipCore

struct SystemClock: CaretClipCore.Clock {
    var now: Date { Date() }
}

@MainActor
struct SystemScheduler: Scheduler {
    func schedule(
        after delay: TimeInterval, repeating interval: TimeInterval?, tolerance: TimeInterval,
        _ action: @escaping @MainActor @Sendable () async -> Void
    ) -> Cancellation {
        let timer = Timer(fire: Date(timeIntervalSinceNow: delay), interval: interval ?? 0, repeats: interval != nil) { _ in
            Task { @MainActor in await action() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return { timer.invalidate() }
    }
}

@MainActor
struct SystemWorkspaceMonitor: WorkspaceMonitor {
    let pasteboard: any PasteboardClient
    var frontmostApplication: ClipSource { Self.source(NSWorkspace.shared.frontmostApplication) }
    var isLowPowerModeEnabled: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    var isScreenAwake: Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }

    private nonisolated static func source(_ app: NSRunningApplication?) -> ClipSource {
        guard let id = app?.bundleIdentifier else { return .unknown }
        return .application(bundleID: id, displayName: app?.localizedName ?? id)
    }

    func observe(_ receive: @escaping @MainActor @Sendable (WorkspaceEvent) -> Void) -> Cancellation {
        let center = NSWorkspace.shared.notificationCenter
        let events: [Notification.Name: WorkspaceEvent] = [
            NSWorkspace.screensDidSleepNotification: .screenSleep,
            NSWorkspace.screensDidWakeNotification: .screenWake,
            NSWorkspace.willSleepNotification: .systemSleep,
            NSWorkspace.didWakeNotification: .systemWake,
        ]
        var tokens = events.map { name, event in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { receive(event) }
            }
        }
        tokens.append(center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { note in
            let count = pasteboard.changeCount
            let source = Self.source(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            MainActor.assumeIsolated { receive(.didDeactivateApplication(source, changeCount: count)) }
        })
        let power = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            let enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
            MainActor.assumeIsolated { receive(.lowPowerModeChanged(enabled)) }
        }
        return {
            tokens.forEach(center.removeObserver)
            NotificationCenter.default.removeObserver(power)
        }
    }
}

@MainActor
final class SystemPowerActivityController: PowerActivityController {
    private var activity: NSObjectProtocol?

    func beginActivity() {
        guard activity == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Clipboard capture")
    }

    func endActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }
}

struct URLSessionHTTPClient: HTTPClient {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

struct SystemFileExistenceProber: FileExistenceProbing {
    func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
}
