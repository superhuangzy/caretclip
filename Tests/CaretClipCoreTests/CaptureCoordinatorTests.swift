import CaretClipCore
import Foundation
import Testing

@MainActor
final class FakeEnvironment: WorkspaceMonitor, PowerActivityController, Scheduler {
    var frontmostApplication = ClipSource.application(bundleID: "org.front", displayName: "Front")
    var isLowPowerModeEnabled = false
    var isScreenAwake = true
    var observation: (@MainActor @Sendable (WorkspaceEvent) -> Void)?
    var timer: (@MainActor @Sendable () async -> Void)?
    var interval: TimeInterval?
    var delay: TimeInterval?
    var tolerance: TimeInterval?
    var acquisitions = 0
    var releases = 0

    func observe(_ receive: @escaping @MainActor @Sendable (WorkspaceEvent) -> Void) -> Cancellation {
        observation = receive
        return { self.observation = nil }
    }

    func schedule(
        after delay: TimeInterval, repeating interval: TimeInterval?, tolerance: TimeInterval,
        _ action: @escaping @MainActor @Sendable () async -> Void
    ) -> Cancellation {
        self.delay = delay
        self.interval = interval
        self.tolerance = tolerance
        timer = action
        return { self.timer = nil }
    }

    func beginActivity() { acquisitions += 1 }
    func endActivity() { releases += 1 }
}

@MainActor @Test func activePollingOwnsOnePowerActivityUntilStop() async {
    let board = FakePasteboard()
    let environment = FakeEnvironment()
    var results: [CapturedClip] = []
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: FakeClock()),
        workspace: environment, scheduler: environment, power: environment
    ) { results.append($0) }
    await capture.start()
    await capture.start()
    #expect(environment.interval == 0.5)
    #expect(environment.tolerance == 0.1)
    #expect(environment.acquisitions == 1)
    board.copy([["public.utf8-plain-text": Data("timer".utf8)]])
    await environment.timer?()
    #expect(results.map(\.clip.source) == [environment.frontmostApplication])
    board.copy([["public.utf8-plain-text": Data("panel".utf8)]])
    await capture.pollNow()
    #expect(results.last?.payload == .plainText("panel"))
    await capture.stop()
    await capture.stop()
    #expect(environment.releases == 1)
    #expect(environment.timer == nil)
    #expect(environment.observation == nil)
}

@MainActor @Test func deactivationAndSleepFollowWorkspaceState() async {
    let board = FakePasteboard()
    let environment = FakeEnvironment()
    var sources: [ClipSource] = []
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: FakeClock()),
        workspace: environment, scheduler: environment, power: environment
    ) { sources.append($0.clip.source) }
    await capture.start()
    let copy = [["public.utf8-plain-text": Data("copy".utf8)]]
    let editor = ClipSource.application(bundleID: "org.editor", displayName: "Editor")
    board.copy(copy)
    environment.observation?(.didDeactivateApplication(editor, changeCount: board.changeCount))
    await capture.pollNow()
    #expect(sources == [editor])
    board.copy(copy)
    let passwords = ClipSource.application(bundleID: "com.apple.Passwords", displayName: "Passwords")
    environment.observation?(.didDeactivateApplication(passwords, changeCount: board.changeCount))
    await capture.pollNow()
    #expect(board.requested.isEmpty)
    environment.observation?(.lowPowerModeChanged(true))
    #expect(environment.interval == 1)
    #expect(environment.tolerance == 0.3)
    #expect(environment.releases == 1)
    environment.observation?(.lowPowerModeChanged(false))
    #expect(environment.acquisitions == 2)
    environment.observation?(.screenSleep)
    environment.observation?(.systemSleep)
    #expect(environment.timer == nil)
    #expect(environment.releases == 2)
    board.copy(copy)
    environment.observation?(.systemWake)
    #expect(board.requested.isEmpty)
    environment.observation?(.screenWake)
    #expect(environment.acquisitions == 3)
    #expect(environment.interval == 0.5)
    await capture.stop()
    #expect(sources == [editor, environment.frontmostApplication])
}

@MainActor @Test(arguments: [false, true])
func queuedDeactivationCannotReadANewerCopyFromAnExcludedApp(switchedAgain: Bool) async {
    let board = FakePasteboard()
    let environment = FakeEnvironment()
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: FakeClock()),
        workspace: environment, scheduler: environment, power: environment
    ) { _ in Issue.record("Captured an excluded copy") }
    await capture.start()
    let event = WorkspaceEvent.didDeactivateApplication(environment.frontmostApplication, changeCount: board.changeCount)
    environment.frontmostApplication = .application(bundleID: "com.apple.Passwords", displayName: "Passwords")
    board.copy([["public.utf8-plain-text": Data("excluded".utf8)]])
    let passwordEvent = WorkspaceEvent.didDeactivateApplication(environment.frontmostApplication, changeCount: board.changeCount)
    if switchedAgain { environment.frontmostApplication = .application(bundleID: "org.editor", displayName: "Editor") }
    environment.observation?(event)
    if switchedAgain { environment.observation?(passwordEvent) }
    await capture.pollNow()
    #expect(board.requested.isEmpty)
    await capture.stop()
}

@MainActor @Test(arguments: [false, true])
func anAlreadyQueuedPollUsesTheDeactivatingSourceBeforeReadingPayload(fromTimer: Bool) async throws {
    let board = FakePasteboard()
    let environment = FakeEnvironment()
    let passwords = ClipSource.application(bundleID: "com.apple.Passwords", displayName: "Passwords")
    environment.frontmostApplication = passwords
    var captured: [ClipSource] = []
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: FakeClock()),
        workspace: environment, scheduler: environment, power: environment
    ) { captured.append($0.clip.source) }
    await capture.start()
    let timer = try #require(environment.timer)
    let pending = Task {
        if fromTimer { await timer() } else { await capture.pollNow() }
    }
    board.copy([["public.utf8-plain-text": Data("excluded".utf8)]])
    environment.observation?(.didDeactivateApplication(passwords, changeCount: board.changeCount))
    let editor = ClipSource.application(bundleID: "org.editor", displayName: "Editor")
    environment.frontmostApplication = editor
    environment.observation?(.didDeactivateApplication(editor, changeCount: board.changeCount))
    await pending.value
    await capture.pollNow()
    #expect(board.requested.isEmpty)
    #expect(captured.isEmpty)
    board.copy([["public.utf8-plain-text": Data("ordinary".utf8)]])
    environment.observation?(.didDeactivateApplication(editor, changeCount: board.changeCount))
    await capture.stop()
    #expect(captured == [editor])
}

@Test func stalePollLeavesReplacementForItsOwnSource() async {
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    let old = board.changeCount
    board.copy([["public.utf8-plain-text": Data("editor".utf8)]])
    #expect(await pipeline.pollNow(matching: old) == nil)
    #expect(board.requested.isEmpty)
    let editor = ClipSource.application(bundleID: "org.editor", displayName: "Editor")
    #expect(await pipeline.pollNow(source: editor)?.clip.source == editor)
}

@MainActor @Test func accessRefreshDuringManualPauseShowsDenialAndSkipsStaleCopiesOnRecovery() async {
    let board = FakePasteboard()
    let environment = FakeEnvironment()
    var results: [CapturedClip] = []
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: FakeClock()),
        workspace: environment, scheduler: environment, power: environment
    ) { results.append($0) }
    await capture.start()
    await capture.pause(.manual)
    #expect(await capture.refreshAccess() == .default)
    #expect(capture.state == .paused(.manual))
    #expect(environment.timer == nil)
    board.accessBehavior = .alwaysDeny
    #expect(await capture.refreshAccess() == .alwaysDeny)
    #expect(capture.state == .accessDenied)
    #expect(AppPreferences().statusNotice(capture: capture.state, access: .granted, updateAvailable: false) == .recoverClipboard)
    #expect(environment.timer != nil)
    #expect(environment.acquisitions == 1)
    board.copy([["public.plain-text": Data("denied".utf8)]])
    board.accessBehavior = .alwaysAllow
    #expect(await capture.refreshAccess() == .alwaysAllow)
    #expect(capture.state == .active)
    #expect(environment.acquisitions == 2)
    await capture.pollNow()
    #expect(board.requested.isEmpty)
    board.copy([["public.plain-text": Data("new".utf8)]])
    #expect(await capture.refreshAccess() == .alwaysAllow)
    #expect(board.requested.isEmpty)
    await capture.pollNow()
    #expect(results.map(\.payload) == [.plainText("new")])
    await capture.stop()
}

@MainActor @Test func timedPauseAndDenialControlPowerAndResumption() async {
    let board = FakePasteboard()
    let clock = FakeClock()
    let environment = FakeEnvironment()
    board.accessBehavior = .alwaysDeny
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: clock),
        workspace: environment, scheduler: environment, power: environment
    ) { _ in Issue.record("Unexpected capture during pause") }
    await capture.start()
    #expect(capture.state == .accessDenied)
    #expect(environment.acquisitions == 0)
    board.accessBehavior = .default
    await environment.timer?()
    #expect(environment.acquisitions == 1)
    let until = clock.now.addingTimeInterval(300)
    await capture.pause(.timed(until: until))
    #expect(environment.releases == 1)
    #expect(environment.interval == nil)
    #expect(environment.delay == 300)
    clock.now = until
    board.copy([["public.plain-text": Data("timed".utf8)]])
    await environment.timer?()
    #expect(capture.state == .active)
    #expect(board.requested.isEmpty)
    #expect(environment.acquisitions == 2)
    await capture.pause(.manual)
    #expect(environment.timer == nil)
    #expect(environment.releases == 2)
    await capture.resume()
    #expect(environment.acquisitions == 3)
    await capture.pause(.ignoreNextCopy)
    board.copy([["public.plain-text": Data("ignored".utf8)]])
    await environment.timer?()
    #expect(environment.releases == 3)
    #expect(environment.acquisitions == 4)
    board.accessBehavior = .alwaysDeny
    await environment.timer?()
    #expect(environment.releases == 4)
    await capture.stop()
    #expect(environment.releases == 4)
}

@MainActor @Test func stoppingListenerDrainsPendingCaptureBeforeClosingStorage() async {
    let board = FakePasteboard()
    let environment = FakeEnvironment()
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (release, gate) = AsyncStream<Void>.makeStream()
    var committed = false
    let capture = CaptureCoordinator(
        pipeline: CapturePipeline(pasteboard: board, clock: FakeClock()),
        workspace: environment, scheduler: environment, power: environment
    ) { _ in
        signal.finish()
        for await _ in release {}
        committed = true
    }
    await capture.start()
    board.copy([["public.plain-text": Data("pending".utf8)]])
    let timerPoll = Task { await capture.pollNow() }
    for await _ in started {}
    Task { @MainActor in gate.finish() }
    await capture.stop()
    #expect(committed)
    await timerPoll.value
}
