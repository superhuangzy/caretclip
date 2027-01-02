import CaretClipCore
import Foundation

struct Metric: Encodable {
    enum Check: String, Encodable { case p95 = "P95", max }

    let interval: String?
    let name: String
    let count: Int
    let unit: String
    let p50: Double
    let p95: Double
    let p99: Double
    let maximum: Double
    let budget: Double?
    let check: Check
    let status: String

    init(_ interval: ClipInterval?, _ name: String, samples: [Double], unit: String = "ms",
         budget: Double?, check: Check = .p95)
    {
        let sorted = samples.sorted()
        precondition(!sorted.isEmpty)
        func percentile(_ percent: Int) -> Double {
            sorted[(sorted.count * percent - 1) / 100]
        }
        self.interval = interval?.name
        self.name = name
        self.unit = unit
        count = sorted.count
        p50 = percentile(50)
        p95 = percentile(95)
        p99 = percentile(99)
        maximum = percentile(100)
        self.budget = budget
        self.check = check
        if let budget {
            status = (check == .max ? maximum : p95) <= budget ? "PASS" : "FAIL"
        } else {
            status = "INFO"
        }
    }
}

struct Run: Encodable {
    let scale: Scale
    let metrics: [Metric]
}

struct BenchmarkReport: Encodable {
    let seed = Corpus.seed
    let runs: [Run]
    let scope = "离线测量 Core 启动至首屏、暖池面板准备、合成锚点几何、检索、采集、高亮与预览。内存为进程 phys_footprint，1 MB = 1,048,576 B。"
    let manual = [
        "状态栏就绪与首屏 50 条 ≤ 300 ms",
        "真实首帧 P95，L3 ≤ 25 ms，L1/L2 ≤ 50 ms，AX 单次硬超时 200 ms",
        "跨应用粘贴 P95 ≤ 60 ms，含焦点归还 20–40 ms，自身开销 ≤ 20 ms",
        "应用空闲 CPU ≤ 0.5%，唤醒 ≤ 3 次/秒，暂停、息屏和低电量唤醒趋近 0",
        "TextKit 2 首处命中两段居中 ≤ 10 ms，误差 ≤ 1 pt。用活动监视器确认 1200×12000 长图放大到 4× 时无额外放大位图，关窗后内存即时回落",
    ]

    func exitStatus(for options: BenchmarkOptions) -> Int32 {
        let failed = runs.contains { run in run.metrics.contains { $0.status == "FAIL" } }
        return options.checkBudget && failed ? 1 : 0
    }

    func render(_ format: BenchmarkOptions.Format) throws -> String {
        if format == .json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try String(decoding: encoder.encode(self), as: UTF8.self)
        }
        func number(_ value: Double) -> String { String(format: "%.3f", value) }
        var lines = ["# CaretClipBench", "", "Seed \(seed)", "", scope]
        for run in runs {
            lines += ["", "## \(run.scale.rawValue)", "",
                      "| 区间 | 指标 | 单位 | N | P50 | P95 | P99 | Max | 预算 | 判定 |",
                      "| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | --- | --- |"]
            for row in run.metrics {
                let limit = row.budget.map { "\(row.check.rawValue) ≤ \(number($0))" } ?? "—"
                let fields = [row.interval ?? "—", row.name, row.unit, String(row.count),
                              number(row.p50), number(row.p95), number(row.p99), number(row.maximum), limit, row.status]
                lines.append("| " + fields.joined(separator: " | ") + " |")
            }
        }
        lines += ["", "## 待真机验证", ""] + manual.map { "- \($0)" }
        return lines.joined(separator: "\n")
    }
}
