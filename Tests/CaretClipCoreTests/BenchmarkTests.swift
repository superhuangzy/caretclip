@testable import CaretClipBench
import CaretClipCore
import Foundation
import Testing

@Test func instrumentsAndBenchShareStableIntervalNames() {
    let intervals: [ClipInterval] = [.coldLaunch, .panelOpen, .search, .capture]
    #expect(intervals.map(\.name) == [
        "cold_launch_and_warmup", "panel_open_and_anchor",
        "search_tier1_and_tier2", "capture_normalize_and_thumb",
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
    for query in ["行", "银行", "zhaoshangyinhang", "zsyh", "账单 招商", "gcb"] {
        let row = try #require(rows["Tier 1 \(query)"])
        #expect(row.count == 2)
        #expect(row.p50 > 0 && row.budget == 1)
    }
    #expect(rows["Tier 2 long text"]?.budget == 30)
    #expect(rows["Tier 2 file paths"]?.budget == 30)
    let overlap = try #require(rows["Tier 2 full source promotions"])
    #expect(overlap.count == 2 && overlap.budget == 30)
    #expect(overlap.p95 > 0)
    #expect(rows["Panel preparation L1"]?.budget == 50)
    #expect(rows["Panel preparation L2"]?.budget == 50)
    #expect(rows["Panel preparation L3"]?.budget == 25)
    for name in ["PlainText", "RichText"] {
        let row = try #require(rows[name])
        #expect(row.count == 2 && row.p50 > 0 && row.budget == 15)
    }
    #expect(rows["5K PNG thumbnail"]?.budget == 100)
    #expect(rows["5K phys_footprint Δ"]?.budget == 10)
    for action in ["Dismiss preview", "Close panel"] {
        #expect(rows["\(action) Full"]?.maximum == 0)
        #expect(rows["\(action) phys_footprint Δ"]?.budget == 15)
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
    #expect(page.contains { $0.pinyinInitials.contains("zsyh") })
    #expect(page.contains { $0.fileSnapshots.count == 1000 })
    #expect(page.contains { $0.kind == .plainText && $0.totalPayloadBytes > 512 })
    #expect(Set(page.compactMap(\.imageMetadata?.width)).count > 1)
    #expect(try await reopened.storageUsage().thumbnailBytes > 0)
    let seeded = try Corpus.clip(42)
    #expect(try await reopened.load(seeded.clip.id) == seeded)
    try await reopened.close()
}

@Test func benchmarkReportsNearestRankAndGatesOnlyRequestedStrictRuns() throws {
    let sample = Metric(.search, "Tier 1", samples: (1 ... 100).reversed().map(Double.init), budget: 95)
    let report = BenchmarkReport(runs: [Run(scale: .ten, metrics: [sample])])
    let strict = try BenchmarkOptions(["--check-budget"])
    #expect(report.exitStatus(for: strict) == 0)
    let json = try #require(try JSONSerialization.jsonObject(with: Data(report.render(.json).utf8)) as? [String: Any])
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
