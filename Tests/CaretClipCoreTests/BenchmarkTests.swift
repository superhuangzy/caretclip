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
