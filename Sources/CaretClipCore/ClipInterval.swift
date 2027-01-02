import os

public struct ClipInterval: Sendable {
    public static let coldLaunch = ClipInterval("cold_launch_and_warmup", category: "storage")
    public static let panelOpen = ClipInterval("panel_open_and_anchor", category: "panel")
    public static let search = ClipInterval("search_tier1_and_tier2", category: "search")
    public static let capture = ClipInterval("capture_normalize_and_thumb", category: "capture")
    public static let highlightAndPreview = ClipInterval("highlight_and_preview", category: "panel")

    private let poster: OSSignposter
    private let label: StaticString
    package var name: String { label.description }

    private init(_ label: StaticString, category: String) {
        self.label = label
        poster = OSSignposter(subsystem: AppIdentity.current.logSubsystem, category: category)
    }

    public struct Token: Sendable {
        fileprivate let interval: ClipInterval
        fileprivate let state: OSSignpostIntervalState

        public func end() {
            interval.poster.endInterval(interval.label, state)
        }
    }

    public func begin() -> Token {
        Token(interval: self, state: poster.beginInterval(label, id: poster.makeSignpostID()))
    }
}
