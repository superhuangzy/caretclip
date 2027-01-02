import CaretClipCore
import Foundation

extension Benchmark {
    func highlights() throws -> [Metric] {
        let file = FileSnapshot(path: "/Projects/review/notes.txt", displayName: "notes.txt", isDirectory: false, utTypeIdentifier: "public.text")
        let deep = try Corpus.clip(1).payload
        let cases: [(ClipPayload, String, ClipMatch.Channel, [String])] = try [
            (.plainText("招商银行 账单"), "账单 招商", .exact, ["招商", "账单"]),
            (.plainText("git checkout -b feature"), "gcb feature", .fuzzy, ["g", "c", "b", "feature"]),
            (.plainText("招商-EU 银行"), "shāngyín", .pinyin, ["商", "银"]),
            (.plainText("单 曾 老师"), "scls", .initials, ["单", "曾", "老师"]),
            (deep, "离线校验", .exact, ["离线校验"]),
            (.fileList([file]), "review txt", .path, ["review", "txt"]),
            (.plainText("Open recent project"), "firefox project", .source, ["project"]),
            (.richText(plainText: "行业报告", rtf: nil, html: Data("<b>行业报告</b>".utf8)), "报告", .exact, ["报告"]),
            (.plainText("重庆火锅"), "chongqing", .pinyin, ["重庆"]),
            (.plainText("招商银行"), "zsyh", .initials, ["招商银行"]),
            (.plainText("git checkout -b release"), "gcb", .fuzzy, ["g", "c", "b"]),
            (.plainText("Straße 👩‍💻"), "STRASSE", .exact, ["Straße"]),
            (.plainText("https://example.org/news/"), "example news", .exact, ["example", "news"]),
            (.plainText("Music"), "firefox", .source, []),
            (Corpus.png(width: 120, height: 80), "png 120", .exact, ["PNG", "120"]),
        ]
        let clips = cases.map { CapturedClip(payload: $0.0, source: Corpus.FirefoxHits.source, copiedAt: Corpus().now).clip }
        // Spread 1,001 hits across 500 KiB so the cap is reached only on the final line.
        let prefix = String(repeating: "Reading cache and retrying the previous request.\n", count: 10)
            .padding(toLength: 500, withPad: " ", startingAt: 0)
        let document = String(repeating: prefix + "CHECK ready\n", count: 999) + prefix + "CHECK CHECK\n"
        var rowTimes: [Double] = []
        var scanTimes: [Double] = []
        for _ in 0 ..< samples {
            let start = Stopwatch()
            let rows = cases.indices.map { index in
                let (payload, query, channel, _) = cases[index]
                let row = RowHighlight(clips[index], freeText: query, channel: channel)
                guard row.needsPlainText else { return row }
                return RowHighlight(clips[index], freeText: query, channel: channel, plainText: payload.plainText)
            }
            rowTimes.append(start.ms)
            guard rows.count == 15, rows.contains(where: \.hasLeadingEllipsis) else { throw BenchmarkError.invalidSample("row window") }
            for (row, (_, query, channel, expected)) in zip(rows, cases) {
                let painted = row.ranges.map { (row.text as NSString).substring(with: $0) }
                guard painted == expected, !row.needsPlainText, channel != .path || row.badge == .path,
                      channel != .source || row.sourceRanges == [NSRange(location: 0, length: 7)]
                else { throw BenchmarkError.invalidSample(query) }
            }

            let scan = Stopwatch()
            let result = PreviewHighlights(document, freeText: "check")
            scanTimes.append(scan.ms)
            guard result.isCapped, result.matches.count == 1000,
                  result.matches.first?.first == NSRange(location: 500, length: 5),
                  result.matches.last?.first == NSRange(location: 511_988, length: 5)
            else { throw BenchmarkError.invalidSample("500 KB exact scan") }
        }
        return [
            Metric(.highlightAndPreview, "15 mixed rows", samples: rowTimes, budget: 3),
            Metric(.highlightAndPreview, "500 KB exact scan", samples: scanTimes, budget: 10),
        ]
    }
}
