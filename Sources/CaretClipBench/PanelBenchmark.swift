import CaretClipCore
import CoreGraphics
import Foundation

@MainActor
private struct ManualScheduler: Scheduler {
    func schedule(after _: TimeInterval, repeating _: TimeInterval?, tolerance _: TimeInterval,
                  _: @escaping @MainActor @Sendable () async -> Void) -> Cancellation
    {
        {}
    }
}

private enum Anchor: String, CaseIterable, AccessibilityProbe {
    case caret = "L1", compact = "L2", pointer = "L3"

    var axTrusted: Bool { self != .pointer }
    var postEventAccess: Bool { false }
    var isSecureEventInputEnabled: Bool { false }

    func focusedElement() async -> AccessibilityFocus {
        let caret = CGRect(x: 500, y: 250, width: 0, height: 18)
        let control = CGRect(x: 490, y: 250, width: 280, height: 32)
        return AccessibilityFocus(caret: self == .caret ? caret : nil, control: control)
    }

    func requestAccess() {}
    func resetAccessibility(bundleID _: String) async throws {}
}

@MainActor
extension Benchmark {
    func preview(_ store: ClipStore, clip: Clip, prefix: String = "") async throws -> [Metric] {
        let panel = QuickPanelState(clock: Corpus(), scheduler: ManualScheduler())
        let result = try await store.searchPrefix("", filter: .images)
        var metrics: [Metric] = []
        for closePanel in [false, true] {
            let action = prefix + (closePanel ? "Close panel" : "Dismiss preview")
            panel.open()
            panel.filter = .images
            panel.apply(result, query: "", filter: .images)
            panel.handle(.spaceDown)
            panel.handle(.spaceUp)
            let baseline = try footprint()
            guard try await panel.loadPreview(in: store)?.clip.id == clip.id else { throw BenchmarkError.invalidSample("CAS original") }
            try autoreleasepool {
                guard let image = panel.preview.fullImage, image.width == clip.imageMetadata?.width, image.height == clip.imageMetadata?.height,
                      let space = image.colorSpace, let pixels = image.dataProvider?.data
                else { throw BenchmarkError.invalidSample("decoded pixels") }
                // ImageIO and malloc may reuse purgeable storage. Give the panel independently resident pages.
                let count = image.bytesPerRow * image.height
                guard CFDataGetLength(pixels) == count,
                      let address = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), address != MAP_FAILED
                else { throw BenchmarkError.invalidSample("resident pixels") }
                CFDataGetBytes(pixels, CFRangeMake(0, count), address.assumingMemoryBound(to: UInt8.self))
                let copy = NSData(bytesNoCopy: address, length: count) { munmap($0, $1) }
                guard let provider = CGDataProvider(data: copy as CFData),
                      let decoded = CGImage(
                          width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                          bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space,
                          bitmapInfo: image.bitmapInfo, provider: provider, decode: nil,
                          shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent
                      )
                else { throw BenchmarkError.invalidSample("resident image") }
                panel.cacheFullImage(decoded, for: clip.id)
            }
            guard panel.preview.fullImage != nil else { throw BenchmarkError.invalidSample("cache full image") }
            let open = try footprint()
            if closePanel { panel.close() } else { panel.handle(.escape) }
            let delta = try footprint() - baseline
            let fullCount: Double = panel.preview.fullImage == nil ? 0 : 1
            metrics.append(Metric(nil, "\(action) open phys_footprint Δ", samples: [open - baseline], unit: "MB", budget: nil))
            metrics.append(Metric(nil, "\(action) Full", samples: [fullCount], unit: "images", budget: 0, check: .max))
            metrics.append(Metric(nil, "\(action) phys_footprint Δ", samples: [delta], unit: "MB", budget: 15, check: .max))
            if !closePanel { panel.close() }
        }
        return metrics
    }

    func panel(_ store: ClipStore) async throws -> [Metric] {
        let panel = QuickPanelState(clock: Corpus(), scheduler: ManualScheduler())
        let screen = PanelScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                 visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 836))
        let pointer = CGPoint(x: 360, y: 200)
        var metrics: [Metric] = []
        for probe in Anchor.allCases {
            var times: [Double] = []
            for _ in 0 ..< samples {
                defer { panel.close() }
                let interval = ClipInterval.panelOpen.begin()
                defer { interval.end() }
                let start = Stopwatch()
                panel.open(pointer: pointer)
                let result = try await store.searchPrefix("", limit: .max)
                panel.apply(result, query: "", filter: .all)
                let visible = try await store.clips(for: Array(result.hits.prefix(9)))
                let size = panel.panelSize(capture: .active, access: .granted)
                let placement = await PanelPlacement.resolve(strategy: .caretFirst, probe: probe, screens: [screen],
                                                             pointer: pointer, size: size)
                times.append(start.ms)
                guard visible.count == 9, panel.selectedID != nil, let placement, placement.frame.size == size, !placement.frame.isEmpty else {
                    throw BenchmarkError.invalidSample("panel")
                }
                switch (probe, placement.anchor) {
                case (.caret, .caret), (.compact, .compactControl), (.pointer, .pointer): break
                default: throw BenchmarkError.invalidSample(probe.rawValue)
                }
            }
            metrics.append(Metric(.panelOpen, "Panel preparation \(probe.rawValue)", samples: times, budget: probe == .pointer ? 25 : 50))
        }
        return metrics
    }
}
