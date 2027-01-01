import Foundation

// In Swift 6.1.2 Release builds, top-level await collides with the SwiftPM test runner's async entry point.
Task { @MainActor () -> Never in
    do {
        let options = try BenchmarkOptions(Array(CommandLine.arguments.dropFirst()))
        var runs: [Run] = []
        for scale in options.scales {
            try await runs.append(Benchmark(scale: scale, samples: 100).run())
        }
        let report = BenchmarkReport(runs: runs)
        try print(report.render(options.format))
        exit(report.exitStatus(for: options))
    } catch {
        let message = if case BenchmarkError.usage = error {
            "Usage: CaretClipBench [--scale 1k,10k,50k] [--format markdown|json] [--check-budget]"
        } else {
            "CaretClipBench: \(error)"
        }
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }
}

dispatchMain()
