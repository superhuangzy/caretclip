import CaretClipCore
import Foundation
import ImageIO
import os

private final class OfflinePasteboard: PasteboardClient {
    private let state = OSAllocatedUnfairLock(initialState: (count: 0, items: [[String: Data]]()))
    let accessBehavior = PasteboardAccessBehavior.alwaysAllow
    var changeCount: Int { state.withLock { $0.count } }
    var types: Set<String> { state.withLock { Set($0.items.flatMap(\.keys)) } }
    func sourceMetadata() -> (bundleID: String, displayName: String?)? { nil }
    func plainText(fromRTF _: Data) -> String? { nil }

    func readItems() -> [PasteboardItemReader] {
        state.withLock { $0.items }.map { item in
            PasteboardItemReader(types: Set(item.keys)) { item[$0] }
        }
    }

    func replaceContents(with items: [[String: Data]]) -> Int {
        state.withLock {
            $0.count += 1
            $0.items = items
            return $0.count
        }
    }
}

extension Benchmark {
    func capture(_ store: ClipStore) async throws -> [Metric] {
        let board = OfflinePasteboard()
        let pipeline = CapturePipeline(pasteboard: board, clock: Corpus())
        var metrics: [Metric] = []
        for (kind, name) in [(ClipKind.plainText, "PlainText"), (.richText, "RichText")] {
            var times: [Double] = []
            for index in 0 ..< samples {
                let text = "招商银行 报告 \(index)"
                let item = kind == .plainText
                    ? ["public.utf8-plain-text": Data(text.utf8)]
                    : ["public.html": Data("<strong>\(text)</strong>".utf8)]
                _ = board.replaceContents(with: [item])
                let interval = ClipInterval.capture.begin()
                defer { interval.end() }
                let start = Stopwatch()
                guard let capture = await pipeline.pollNow() else { throw BenchmarkError.invalidSample(name) }
                let saved = try await store.save(capture)
                times.append(start.ms)
                guard saved.kind == kind, saved.pinyinInitials.hasPrefix("zsyh"), saved.id == capture.clip.id else {
                    throw BenchmarkError.invalidSample(name)
                }
            }
            metrics.append(Metric(.capture, name, samples: times, budget: 15))
        }

        let payload = try autoreleasepool { try Corpus.png(width: 5120, height: 2880) }
        let saved = try await store.save(CapturedClip(payload: payload, source: .unknown, copiedAt: Corpus().now))
        var times: [Double] = []
        var deltas: [Double] = []
        for _ in 0 ..< samples {
            try await store.clearThumbnails()
            let baseline = try footprint()
            let sampler = Task.detached {
                var peak = baseline
                while !Task.isCancelled {
                    peak = try max(peak, footprint())
                    try? await Task.sleep(for: .milliseconds(1))
                }
                return try max(peak, footprint())
            }
            defer { sampler.cancel() }
            let interval = ClipInterval.capture.begin()
            defer { interval.end() }
            let start = Stopwatch()
            let png = try await store.thumbnail(for: saved.id)
            times.append(start.ms)
            sampler.cancel()
            try await deltas.append(sampler.value - baseline)
            guard let png, let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == 320, image.height == 180
            else { throw BenchmarkError.invalidSample("thumbnail") }
        }
        metrics.append(Metric(.capture, "5K PNG thumbnail", samples: times, budget: 100))
        metrics.append(Metric(.capture, "5K phys_footprint Δ", samples: deltas, unit: "MB", budget: 10, check: .max))
        try await metrics.append(contentsOf: preview(store, clip: saved))
        return metrics
    }

    func imagePreviews(_ store: ClipStore) async throws -> [Metric] {
        var metrics: [Metric] = []
        for (width, height, budget) in [(1200, 12000, 60.0), (7000, 7000, 120.0)] {
            let payload = try autoreleasepool { try Corpus.png(width: width, height: height, alpha: true) }
            let name = "\(width)×\(height) decode"
            guard case let .image(bytes, _) = payload else { throw BenchmarkError.invalidSample(name) }
            let original = CGSize(width: width, height: height)
            let tall = height > width
            let expected = tall ? original : CGSize(width: 6000, height: 6000)
            var times: [Double] = []
            for _ in 0 ..< samples {
                let start = Stopwatch()
                let image = try await PreviewImage.decode(bytes)
                times.append(start.ms)
                let texture = image.cgImage
                guard image.originalPixelSize == original, image.hasAlpha,
                      CGSize(width: texture.width, height: texture.height) == expected
                else { throw BenchmarkError.invalidSample(name) }
            }
            metrics.append(Metric(.highlightAndPreview, name, samples: times, budget: budget))
            if tall {
                let saved = try await store.save(CapturedClip(payload: payload, source: .unknown, copiedAt: Corpus().now))
                try await metrics.append(contentsOf: preview(store, clip: saved, prefix: "1200×12000 "))
            }
        }
        return metrics
    }
}
