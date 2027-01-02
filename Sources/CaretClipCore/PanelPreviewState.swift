import CoreGraphics
import Foundation
import Observation

public extension QuickPanelState {
    func loadPreview(in store: ClipStore) async throws -> CapturedClip? {
        guard isVisible, preview.mode != .hidden, let id = selectedID else { return nil }
        try Task.checkCancellation()
        let request = UUID()
        preview.loadID = request
        do {
            guard let clip = try await store.load(id) else { throw CocoaError(.fileNoSuchFile) }
            try Task.checkCancellation()
            guard preview.loadID == request else { return nil }
            if case let .image(bytes, _) = clip.payload {
                let image = try await PreviewImage.decode(bytes)
                try Task.checkCancellation()
                guard preview.loadID == request else { return nil }
                preview.decodedImage = image
            }
            return clip
        } catch {
            guard preview.loadID == request else { return nil }
            throw error
        }
    }
}

@Observable @MainActor
public final class PanelPreviewState {
    public enum Mode: Sendable { case hidden, locked, peeking, hover }
    public private(set) var mode = Mode.hidden
    package private(set) var documentRevision = 0
    public internal(set) var isInteracting = false
    public internal(set) var decodedImage: PreviewImage?
    public var fullImage: CGImage? { decodedImage?.cgImage }
    @ObservationIgnored fileprivate var loadID: UUID?
    private let clock: any Clock
    private let scheduler: any Scheduler
    private var heldSince: Date?
    private var cancelTimer: Cancellation?
    private var generation = 0
    private var suppressed = false
    private var lastMotion: Date?
    private static let holdDelay = 0.260

    init(clock: any Clock, scheduler: any Scheduler) {
        self.clock = clock
        self.scheduler = scheduler
    }

    private func releaseDocument() {
        documentRevision &+= 1
        isInteracting = false
        loadID = nil
        decodedImage = nil
    }

    func selectionChanged() {
        releaseDocument()
        cancelHover()
        suppressed = false
    }

    func isAiming(from previous: CGPoint?, through point: CGPoint, toward frame: CGRect?) -> Bool {
        let now = clock.now
        defer { lastMotion = now }
        guard mode != .hidden, let frame, let previous, let lastMotion,
              now.timeIntervalSince(lastMotion) < 0.280 else { return false }
        let edge = previous.x < frame.minX ? frame.minX : frame.maxX
        guard edge != previous.x else { return false }
        let fraction = (point.x - previous.x) / (edge - previous.x)
        guard fraction > 0, fraction <= 1 else { return false }
        // Project the motion onto the preview's near edge, allowing slight corner overshoot.
        let y = previous.y + (point.y - previous.y) / fraction
        return y >= frame.minY - 20 && y <= frame.maxY + 20
    }

    public func beginInteraction() {
        guard mode != .hidden else { return }
        isInteracting = true
        if mode == .hover { mode = .locked }
    }

    func hover() {
        guard mode == .hidden, !suppressed, heldSince == nil, cancelTimer == nil else { return }
        schedule(.hover, delay: 0.340)
    }

    func cancelHover() {
        if heldSince == nil { cancel() }
    }

    private func cancel() {
        generation += 1
        cancelTimer?()
        cancelTimer = nil
    }

    private func schedule(_ target: Mode, delay: TimeInterval) {
        cancel()
        cancelTimer = scheduler.schedule(after: delay, repeating: nil, tolerance: 0) { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            lastMotion = clock.now
            mode = target
        }
    }

    func toggle() {
        guard mode == .hidden else { return dismiss() }
        cancel()
        heldSince = nil
        mode = .locked
    }

    func spaceDown() {
        guard heldSince == nil else { return }
        heldSince = clock.now
        schedule(.peeking, delay: Self.holdDelay)
    }

    func spaceUp() -> QuickPanelEffect {
        guard let heldSince else { return .passThrough }
        if mode == .hidden, clock.now < heldSince.addingTimeInterval(Self.holdDelay) {
            toggle()
        } else {
            dismiss()
        }
        return .handled
    }

    package func cancelSpace() {
        guard heldSince != nil else { return }
        cancel()
        heldSince = nil
        if mode == .peeking { dismiss() }
    }

    public func dismiss() {
        releaseDocument()
        cancel()
        lastMotion = nil
        suppressed = true
        heldSince = nil
        mode = .hidden
    }
}
