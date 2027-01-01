import AppKit
import CaretClipCore

struct AppLaunch {
    private static let option = "--relaunched-from-pid"
    let previousPID: pid_t?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        if let index = arguments.firstIndex(of: Self.option), index + 1 < arguments.count,
           let pid = pid_t(arguments[index + 1]), pid > 0
        {
            previousPID = pid
        } else {
            previousPID = nil
        }
    }

    func waitForPreviousProcess(
        clock: some _Concurrency.Clock<Duration> = ContinuousClock(),
        isRunning: @Sendable (pid_t) -> Bool = { kill($0, 0) == 0 || errno != ESRCH }
    ) async throws {
        guard let previousPID else { return }
        let deadline = clock.now.advanced(by: .seconds(3))
        while isRunning(previousPID) {
            try Task.checkCancellation()
            let now = clock.now
            guard now < deadline else { throw CocoaError(.executableLoad) }
            try await clock.sleep(until: min(deadline, now.advanced(by: .milliseconds(25))), tolerance: .zero)
        }
        try Task.checkCancellation()
    }

    @MainActor
    func claimInstance() throws -> FileHandle? {
        let identity = AppIdentity.current
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: identity.bundleID)
        let current = NSRunningApplication.current
        for peer in running where peer.processIdentifier != getpid() && peer.processIdentifier != previousPID && !peer.isTerminated {
            let otherDate = peer.launchDate ?? .distantPast
            let ourDate = current.launchDate ?? .distantPast
            if otherDate < ourDate || (otherDate == ourDate && peer.processIdentifier < getpid()) { return nil }
        }
        return try Self.claimDirectory(identity.dataDirectory)
    }

    /// Launch Services can still be registering two simultaneous starts. Hold the lock until process exit.
    static func claimDirectory(_ directory: URL) throws -> FileHandle? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(component: ".instance").path
        let descriptor = open(path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if descriptor < 0 {
            if errno == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    @MainActor
    static func restart() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.arguments = [option, String(getpid())]
        let app = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        guard app.processIdentifier != getpid() else { throw CocoaError(.executableLoad) }
        requestTermination()
    }

    @MainActor
    static func requestTermination(_ terminate: @escaping @MainActor @Sendable () -> Void = { NSApp.terminate(nil) }) {
        // AppKit waits in a nested run loop for .terminateLater. Leave the main queue free for the shutdown task.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { terminate() }
        }
    }
}
