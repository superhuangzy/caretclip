import CaretClipCore
import Foundation

struct Stopwatch {
    private let start = DispatchTime.now().uptimeNanoseconds
    var ms: Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
}

func footprint() throws -> Double {
    var info = task_vm_info_data_t()
    let words = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size
    var count = mach_msg_type_number_t(words)
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: words) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard status == KERN_SUCCESS, info.phys_footprint > 0 else { throw BenchmarkError.footprint(status) }
    return Double(info.phys_footprint) / 1_048_576
}

struct Benchmark {
    let scale: Scale
    let samples: Int

    func run() async throws -> Run {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func open() throws -> ClipStore {
            try ClipStore(dataDirectory: directory.appending(component: "data"),
                          thumbnailDirectory: directory.appending(component: "thumbs"),
                          clock: Corpus(), retentionPolicy: RetentionPolicy(countLimit: nil))
        }
        let seed = try open()
        let firefox = try await Corpus.populate(seed, scale: scale)
        try await seed.close()

        let (store, startup) = try await launch(open)
        guard try await store.searchPrefix("", limit: 0).counts[.all] == scale.count else {
            throw BenchmarkError.invalidSample("corpus size")
        }
        var metrics = startup
        try await metrics.append(contentsOf: panel(store))
        try await metrics.append(contentsOf: search(store, firefox: firefox))
        try metrics.append(contentsOf: highlights())
        try await metrics.append(contentsOf: capture(store))
        try await metrics.append(contentsOf: imagePreviews(store))
        try await store.close()
        return Run(scale: scale, metrics: metrics)
    }

    private func launch(_ open: () throws -> ClipStore) async throws -> (ClipStore, [Metric]) {
        let interval = ClipInterval.coldLaunch.begin()
        defer { interval.end() }
        let start = Stopwatch()
        let store = try open()
        let query = Stopwatch()
        let page = try await store.recent(limit: 50)
        let firstPage = query.ms
        let elapsed = start.ms
        guard page.count == 50 else { throw BenchmarkError.invalidSample("first page") }
        let warmup = Stopwatch()
        try await store.warmSearch()
        let warm = warmup.ms
        let idle = try footprint()
        return (store, [
            Metric(.coldLaunch, "Core open + first 50", samples: [elapsed], budget: 300, check: .max),
            Metric(.coldLaunch, "SQLite first 50", samples: [firstPage], budget: 2, check: .max),
            Metric(.coldLaunch, "Arena warmup", samples: [warm], budget: [.one: 15, .fifty: 100][scale], check: .max),
            Metric(nil, "Idle phys_footprint", samples: [idle], unit: "MB", budget: [.one: 45, .fifty: 80][scale], check: .max),
        ])
    }

    private func search(_ store: ClipStore, firefox: Corpus.FirefoxHits) async throws -> [Metric] {
        var metrics: [Metric] = []
        let hot: [(String, ClipMatch.Channel)] = [
            ("行", .exact), ("银行", .exact), ("zhaoshangyinhang", .pinyin),
            ("zsyh", .initials), ("账单 招商", .exact), ("gcb", .fuzzy),
        ]
        for (query, channel) in hot {
            var times: [Double] = []
            for _ in 0 ..< samples {
                let start = Stopwatch()
                let result = try await store.searchPrefix(query, limit: .max)
                times.append(start.ms)
                guard result.hits.contains(where: { $0.channel == channel }) else {
                    throw BenchmarkError.invalidSample(query)
                }
            }
            metrics.append(Metric(.search, "Tier 1 \(query)", samples: times, budget: scale.searchBudget))
        }
        let filtered: [(String, ClipSource?, Set<UUID>, ClipMatch.Channel?)] = [
            ("", Corpus.FirefoxHits.source, firefox.all, nil),
            ("app:firefox", nil, firefox.all, nil),
            ("app:firefox zsyh", nil, firefox.bank, .initials),
        ]
        for (query, source, expected, channel) in filtered {
            let name = query.isEmpty ? "selected Firefox" : query
            var times: [Double] = []
            for _ in 0 ..< samples {
                let start = Stopwatch()
                let result = try await store.searchPrefix(query, source: source, limit: .max)
                times.append(start.ms)
                guard !expected.isEmpty, result.hits.count == expected.count, result.counts[.all] == expected.count,
                      Set(result.hits.map(\.id)) == expected, result.hits.allSatisfy({ $0.channel == channel })
                else { throw BenchmarkError.invalidSample(name) }
            }
            metrics.append(Metric(.search, "Tier 1 \(name)", samples: times, budget: scale.searchBudget))
        }
        let deep: [(String, String, ClipMatch.Channel)] = [
            ("离线校验", "long text", .exact), ("归档原件", "file paths", .path), ("app:firefox 离线校", "app:firefox 离线校", .exact),
        ]
        for (query, name, channel) in deep {
            var times: [Double] = []
            for _ in 0 ..< samples {
                let start = Stopwatch()
                var pages: [ClipSearchResults] = []
                for try await result in store.search(query, limit: .max) { pages.append(result) }
                times.append(start.ms)
                guard pages.count == 2, pages[0].hits.isEmpty, pages[1].hits.count == scale.count / 1000,
                      pages[1].counts[.all] == scale.count / 1000, pages[1].hits.allSatisfy({ $0.channel == channel })
                else { throw BenchmarkError.invalidSample(query) }
                if query.hasPrefix("app:") {
                    let clips = try await store.clips(for: pages[1].hits)
                    guard Set(clips.map(\.id)) == firefox.deep, clips.allSatisfy({ $0.source == Corpus.FirefoxHits.source })
                    else { throw BenchmarkError.invalidSample(query) }
                }
            }
            metrics.append(Metric(.search, "Tier 2 \(name)", samples: times, budget: 30))
        }
        var promotions: [Double] = []
        for _ in 0 ..< samples {
            let start = Stopwatch()
            var pages: [ClipSearchResults] = []
            for try await result in store.search("Firefox", limit: .max) { pages.append(result) }
            promotions.append(start.ms)
            guard pages.count == 2, pages[0].hits.count > 100, pages[0].hits.allSatisfy({ $0.channel == .source }),
                  pages[1].hits.filter({ $0.channel == .exact }).count >= scale.count / 100, pages[1].counts == pages[0].counts,
                  pages[1].hits.count == pages[0].hits.count, Set(pages[1].hits.map(\.id)) == Set(pages[0].hits.map(\.id))
            else { throw BenchmarkError.invalidSample("source promotions") }
        }
        metrics.append(Metric(.search, "Tier 2 full source promotions", samples: promotions, budget: 30))
        return metrics
    }
}
