import CaretClipCore
import Foundation
import ImageIO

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

    func focusedElement() async -> (caret: CGRect?, control: CGRect?, isSecure: Bool) {
        let caret = CGRect(x: 500, y: 250, width: 0, height: 18)
        let control = CGRect(x: 490, y: 250, width: 280, height: 32)
        return (self == .caret ? caret : nil, control, false)
    }

    func requestAccess() {}
    func resetAccessibility(bundleID _: String) async throws {}
}

@MainActor
extension Benchmark {
    func preview(_ store: ClipStore, id: UUID) async throws -> [Metric] {
        let panel = QuickPanelState(clock: Corpus(), scheduler: ManualScheduler())
        let result = try await store.searchPrefix("", filter: .images)
        var metrics: [Metric] = []
        for closePanel in [false, true] {
            let action = closePanel ? "Close panel" : "Dismiss preview"
            panel.open()
            panel.filter = .images
            panel.apply(result, query: "", filter: .images)
            panel.handle(.spaceDown)
            panel.handle(.spaceUp)
            let baseline = try footprint()
            guard case let .image(data, _)? = try await store.load(id)?.payload else {
                throw BenchmarkError.invalidSample("CAS original")
            }
            try autoreleasepool {
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                // Retain the decoded pixels themselves. ImageIO can defer or discard its own backing buffer.
                guard let source = CGImageSourceCreateWithData(data as CFData, options),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, options),
                      image.width == 5120, image.height == 2880,
                      let pixels = image.dataProvider?.data, CFDataGetLength(pixels) == image.bytesPerRow * image.height,
                      let provider = CGDataProvider(data: pixels), let space = image.colorSpace,
                      let decoded = CGImage(
                          width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent,
                          bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow, space: space,
                          bitmapInfo: image.bitmapInfo, provider: provider, decode: nil,
                          shouldInterpolate: image.shouldInterpolate, intent: image.renderingIntent
                      )
                else { throw BenchmarkError.invalidSample("5K decode") }
                panel.cacheFullImage(decoded, for: id)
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
                let placement = await PanelPlacement.resolve(strategy: .caretFirst, probe: probe, screens: [screen],
                                                             pointer: pointer, size: CGSize(width: 340, height: 350))
                times.append(start.ms)
                guard visible.count == 9, panel.selectedID != nil, let placement, !placement.frame.isEmpty else {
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
