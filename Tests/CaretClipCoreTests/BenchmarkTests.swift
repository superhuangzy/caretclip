@testable import CaretClipBench
import CaretClipCore
import CoreGraphics
import Foundation
import Testing

@Test func instrumentsAndBenchShareStableIntervalNames() {
    let intervals: [ClipInterval] = [.coldLaunch, .panelOpen, .search, .capture, .highlightAndPreview]
    #expect(intervals.map(\.name) == [
        "cold_launch_and_warmup", "panel_open_and_anchor",
        "search_tier1_and_tier2", "capture_normalize_and_thumb",
        "highlight_and_preview",
    ])
}

@Test func staticFixturesStayBelow200KB() throws {
    let directory = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures")
    let paths = try FileManager.default.subpathsOfDirectory(atPath: directory.path)
    var total = 0
    for path in paths {
        let file = directory.appending(path: path)
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        if info.isRegularFile == true { total += try #require(info.fileSize) }
    }
    #expect(total < 200_000)
}

@Test func benchmarkMeasuresReopenedStoreAndBothSearchTiers() async throws {
    let run = try await Benchmark(scale: .one, samples: 2).run()
    let rows = Dictionary(uniqueKeysWithValues: run.metrics.map { ($0.name, $0) })
    #expect(rows["SQLite first 50"]?.budget == 2)
    #expect(rows["Arena warmup"]?.budget == 15)
    #expect(rows["Idle phys_footprint"]?.maximum ?? 0 > 0)
    #expect(rows["Idle phys_footprint"]?.budget == 45)
    #expect(run.metrics.count { $0.interval == "search_tier1_and_tier2" } == 13)
    for query in ["行", "银行", "zhaoshangyinhang", "zsyh", "账单 招商", "gcb", "selected Firefox", "app:firefox", "app:firefox zsyh"] {
        let row = try #require(rows["Tier 1 \(query)"])
        #expect(row.count == 2)
        #expect(row.p50 > 0 && row.budget == 1)
    }
    #expect(rows["Tier 2 long text"]?.budget == 30)
    #expect(rows["Tier 2 file paths"]?.budget == 30)
    let filtered = try #require(rows["Tier 2 app:firefox 离线校"])
    #expect(filtered.count == 2 && filtered.p95 > 0 && filtered.budget == 30)
    let overlap = try #require(rows["Tier 2 full source promotions"])
    #expect(overlap.count == 2 && overlap.budget == 30)
    #expect(overlap.p95 > 0)
    #expect(rows["Panel preparation L1"]?.budget == 50)
    #expect(rows["Panel preparation L2"]?.budget == 50)
    #expect(rows["Panel preparation L3"]?.budget == 25)
    for (name, budget) in [("15 mixed rows", 3.0), ("500 KB exact scan", 10.0), ("1200×12000 decode", 60.0), ("7000×7000 decode", 120.0)] {
        let row = try #require(rows[name])
        #expect(row.interval == "highlight_and_preview")
        #expect(row.count == 2 && row.p95 > 0 && row.budget == budget)
    }
    for name in ["PlainText", "RichText"] {
        let row = try #require(rows[name])
        #expect(row.count == 2 && row.p50 > 0 && row.budget == 15)
    }
    #expect(rows["5K PNG thumbnail"]?.budget == 100)
    #expect(rows["5K phys_footprint Δ"]?.budget == 10)
    for action in ["Dismiss preview", "Close panel"] {
        #expect(rows["\(action) Full"]?.maximum == 0)
        #expect(rows["\(action) phys_footprint Δ"]?.budget == 15)
        let full = try #require(rows["1200×12000 \(action) Full"])
        #expect(full.maximum == 0 && full.budget == 0)
        #expect(rows["1200×12000 \(action) phys_footprint Δ"]?.budget == 15)
    }
}

@Test func benchmarkCorpusIsRepeatableAndSurvivesReopening() async throws {
    let fixture = ClipStoreTests()
    let store = try fixture.open()
    try await Corpus.populate(store, scale: .one)
    try await store.close()
    let reopened = try fixture.open()
    let page = try await reopened.recent(limit: 1000)
    #expect(page.count == 1000)
    #expect(Set(page.map(\.kind)) == Set(ClipKind.allCases))
    #expect(page.first?.pinnedAt != nil)
    #expect(page.count { $0.source == .unknown } == 20)
    let firefox = ClipSource.application(bundleID: "org.example.app0", displayName: "Firefox")
    let bank = try #require(page.first { $0.id.uuidString == "00000000-0000-4000-8000-000000000002" })
    #expect(bank.source == firefox && bank.pinyinInitials.hasPrefix("zsyh"))
    let deep = try #require(page.first { $0.id.uuidString == "00000000-0000-4000-8000-000000000001" })
    #expect(deep.source == firefox)
    let text = try #require(try await reopened.loadPlainText(deep.id))
    #expect(String(decoding: text.utf8.dropFirst(512), as: UTF8.self).contains("Firefox 离线校验"))
    #expect(page.contains { $0.fileSnapshots.count == 1000 })
    #expect(page.contains { $0.kind == .plainText && $0.totalPayloadBytes > 512 })
    #expect(Set(page.compactMap(\.imageMetadata?.width)).count > 1)
    #expect(try await reopened.storageUsage().thumbnailBytes > 0)
    let seeded = try Corpus.clip(42)
    #expect(try await reopened.load(seeded.clip.id) == seeded)
    try await reopened.close()
}

@Test func oversizeColorPreviewPreservesThePNGStripesAndTransparency() async throws {
    let payload = try autoreleasepool { try Corpus.png(width: 7000, height: 7000, alpha: true) }
    let image = try await PreviewImage.decode(#require(payload.components.first?.data))
    #expect(image.hasAlpha)
    #expect(image.originalPixelSize == CGSize(width: 7000, height: 7000))
    #expect(image.cgImage.width == 6000 && image.cgImage.height == 6000)
    let strip = try #require(image.cgImage.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 24)))
    let context = try #require(CGContext(
        data: nil, width: 1, height: 24, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 24))
    let pixels = try Data(bytes: #require(context.data), count: 24 * context.bytesPerRow)
    #expect(pixels[1] > 240 && pixels[2] > 160 && pixels[0] < 40)
    #expect(pixels[3] == 255)
    #expect(pixels[15 * context.bytesPerRow + 3] == 0)
}

@Test func benchmarkReportsNearestRankAndGatesOnlyRequestedStrictRuns() throws {
    let sample = Metric(.search, "Tier 1", samples: (1 ... 100).reversed().map(Double.init), budget: 95)
    let report = BenchmarkReport(runs: [Run(scale: .ten, metrics: [sample])])
    let strict = try BenchmarkOptions(["--check-budget"])
    #expect(report.exitStatus(for: strict) == 0)
    let json = try #require(try JSONSerialization.jsonObject(with: Data(report.render(.json).utf8)) as? [String: Any])
    let manual = try #require(json["manual"] as? [String])
    #expect(manual.count == 5)
    #expect(manual.last?.contains("TextKit 2") == true && manual.last?.contains("4×") == true)
    let runs = try #require(json["runs"] as? [[String: Any]])
    let metrics = try #require(runs.first?["metrics"] as? [[String: Any]])
    #expect(metrics.first?["p50"] as? Double == 50)
    #expect(metrics.first?["p95"] as? Double == 95)
    #expect(metrics.first?["p99"] as? Double == 99)
    #expect(metrics.first?["status"] as? String == "PASS")
    let slow = Metric(.search, "Tier 1", samples: Array(repeating: 1, count: 94) + Array(repeating: 2, count: 6), budget: 1)
    #expect(BenchmarkReport(runs: [Run(scale: .one, metrics: [slow])]).exitStatus(for: strict) == 1)
    let over = Metric(.capture, "5K Δ", samples: Array(repeating: 1, count: 99) + [10.01], unit: "MB", budget: 10, check: .max)
    let failed = BenchmarkReport(runs: [Run(scale: .one, metrics: [over])])
    #expect(try failed.render(.markdown).contains("FAIL"))
    #expect(try failed.exitStatus(for: BenchmarkOptions([])) == 0)
    #expect(failed.exitStatus(for: strict) == 1)
}

@Test func benchmarkCLIValidatesScaleAndOutputSelection() throws {
    let options = try BenchmarkOptions(["--scale", "50k,1k", "--format", "json", "--check-budget"])
    #expect(options.scales == [.fifty, .one])
    #expect(options.format == .json)
    #expect(options.checkBudget)
    #expect(try BenchmarkOptions([]).scales.map(\.count) == [1000, 10000, 50000])
    for invalid in [["--scale"], ["--scale", "10k,"], ["--scale", "2k"], ["--format", "csv"], ["--check-budgets"]] {
        #expect(throws: BenchmarkError.self) { try BenchmarkOptions(invalid) }
    }
}
