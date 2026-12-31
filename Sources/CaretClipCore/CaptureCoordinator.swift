import Foundation
import Observation

@Observable @MainActor
public final class CaptureCoordinator {
    public private(set) var state: CaptureState = .active
    public let pipeline: CapturePipeline
    private let workspace: any WorkspaceMonitor
    private let scheduler: any Scheduler
    private let power: any PowerActivityController
    private let onCapture: @MainActor (CapturedClip) async -> Void
    private var cancelObservation: Cancellation?
    private var cancelTimer: Cancellation?
    private var pendingPoll: Task<Void, Never>?
    private var screenAwake = true
    private var systemAwake = true
    private var lowPower = false
    private var ownsActivity = false
    private var running: Bool { cancelObservation != nil && screenAwake && systemAwake }

    public init(
        pipeline: CapturePipeline, workspace: any WorkspaceMonitor, scheduler: any Scheduler,
        power: any PowerActivityController, onCapture: @escaping @MainActor (CapturedClip) async -> Void
    ) {
        self.pipeline = pipeline
        self.workspace = workspace
        self.scheduler = scheduler
        self.power = power
        self.onCapture = onCapture
    }

    public func start() async {
        guard cancelObservation == nil else { return }
        screenAwake = workspace.isScreenAwake
        systemAwake = true
        lowPower = workspace.isLowPowerModeEnabled
        cancelObservation = workspace.observe { [weak self] event in await self?.receive(event) }
        state = await pipeline.state
        updateSchedule()
    }

    public func pause(_ pause: CapturePause) async {
        await pipeline.pause(pause)
        await synchronizeState()
    }

    public func resume() async {
        await pipeline.resume()
        await synchronizeState()
    }

    public func refreshAccess() async -> PasteboardAccessBehavior {
        let access = await pipeline.refreshAccess()
        await synchronizeState()
        return access
    }

    private func synchronizeState() async {
        let current = await pipeline.state
        guard current != state else { return }
        state = current
        updateSchedule()
    }

    public func stop() async {
        cancelObservation?()
        cancelObservation = nil
        updateSchedule()
        await pendingPoll?.value
    }

    private func receive(_ event: WorkspaceEvent) async {
        let wasRunning = running
        switch event {
        case let .didDeactivateApplication(source, version):
            // A newer copy may belong to another deactivation already queued behind this one.
            await poll(source: source, matching: version)
            return
        case .screenSleep: screenAwake = false
        case .screenWake: screenAwake = true
        case .systemSleep: systemAwake = false
        case .systemWake: systemAwake = true
        case let .lowPowerModeChanged(value): lowPower = value
        }
        updateSchedule()
        if running, !wasRunning { await pollNow() }
    }

    private func updateSchedule() {
        let needsActivity = running && !lowPower && state == .active
        if needsActivity != ownsActivity {
            if needsActivity { power.beginActivity() } else { power.endActivity() }
            ownsActivity = needsActivity
        }
        cancelTimer?()
        cancelTimer = nil
        guard running else { return }
        if state == .paused(.manual) { return }
        if case let .paused(.timed(until)) = state {
            let delay = max(0, until.timeIntervalSince(pipeline.clock.now))
            cancelTimer = scheduler.schedule(after: delay, repeating: nil, tolerance: 0) { [weak self] in
                await self?.pollNow()
                if self?.state == .paused(.timed(until: until)) { self?.updateSchedule() }
            }
            return
        }
        let interval = lowPower ? 1.0 : 0.5
        cancelTimer = scheduler.schedule(after: interval, repeating: interval, tolerance: lowPower ? 0.3 : 0.1) { [weak self] in
            await self?.pollNow()
        }
    }

    public func pollNow(source: ClipSource? = nil) async {
        let count = pipeline.changeCount
        await poll(source: source ?? workspace.frontmostApplication, matching: count)
    }

    private func poll(source: ClipSource, matching count: Int) async {
        guard running else { return }
        let previous = pendingPoll
        let poll = Task {
            let interval = ClipInterval.capture.begin()
            defer { interval.end() }
            let capture = await pipeline.pollNow(source: source, matching: count)
            await synchronizeState()
            // Panel opens and shutdown both need the last capture committed.
            await previous?.value
            if let capture { await onCapture(capture) }
        }
        pendingPoll = poll
        await poll.value
    }
}
