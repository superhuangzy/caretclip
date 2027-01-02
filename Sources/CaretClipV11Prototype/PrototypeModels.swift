import AppKit
import CaretClipCore
import Foundation
import SwiftUI

// MARK: - Throwaway v1.1 Interactive Prototype Models
// Question: Verify image row thumbnail density (A/B/C/D), search highlight contrast & snippet layout,
// Source Filter narrow-panel UX, and nonactivating side-preview image zoom/pan & TextKit 2 centering
// on real macOS hardware before locking docs/specs/v1.1-spec.md.

enum ThumbnailVariant: String, CaseIterable, Identifiable {
    case A = "A"
    case B = "B"
    case C = "C"
    case D = "D"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .A: "A · 28pt 等高加宽"
        case .B: "B · 48pt 图片静默增高"
        case .C: "C · 仅选中展开 (手风琴)"
        case .D: "D · 48pt + 图片筛选 60pt 宽条"
        }
    }

    var detail: String {
        switch self {
        case .A: "全列表维持 28pt 固定行高，图片缩略图从 24×18 放宽至 42×22pt"
        case .B: "文本/文件 28pt，图片行静态 48pt（72×38pt 缩略图 + 两行信息），↑/↓ 零抖动"
        case .C: "未选中图片行 28pt，选中时动态撑高至 64pt（96×50pt），实测键盘与悬停抖动"
        case .D: "综合列表同 B（48pt），切至「图片」Clip Filter 自动升级 60pt（112×48pt 宽缩略图条）"
        }
    }

    func next() -> ThumbnailVariant {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }

    func previous() -> ThumbnailVariant {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx - 1 + all.count) % all.count]
    }

    func rowHeight(kind: ClipKind, selected: Bool, filter: ClipFilter) -> CGFloat {
        guard kind == .image else { return 28 }
        switch self {
        case .A: return 28
        case .B: return 48
        case .C: return selected ? 64 : 28
        case .D: return filter == .images ? 60 : 48
        }
    }

    func thumbnailSize(selected: Bool, filter: ClipFilter) -> CGSize {
        switch self {
        case .A: CGSize(width: 42, height: 22)
        case .B: CGSize(width: 72, height: 38)
        case .C: selected ? CGSize(width: 96, height: 50) : CGSize(width: 34, height: 20)
        case .D: filter == .images ? CGSize(width: 112, height: 48) : CGSize(width: 72, height: 38)
        }
    }
}

enum ExtremeAspectCrop: String, CaseIterable, Identifiable {
    case fit = "fit"
    case topFill = "topFill"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .fit: "极端图框内 Fit"
        case .topFill: "长图顶对齐 Fill"
        }
    }
}

enum HighlightVariant: String, CaseIterable, Identifiable {
    case A = "A"
    case B1 = "B1"
    case B2 = "B2"
    case antiPattern = "X"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .A: "A · black@30% + 白字"
        case .B1: "B1 · 暖黄 #FFE65C + 黑字"
        case .B2: "B2 · white@90% + 黑字"
        case .antiPattern: "❌ 反模式 white@25% + 白字"
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum AccentPreset: String, CaseIterable, Identifiable {
    case system, blue, purple, pink, red, orange, green, yellow, graphite
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "系统"
        case .blue: "蓝"
        case .purple: "紫"
        case .pink: "粉"
        case .red: "红"
        case .orange: "橙"
        case .green: "绿"
        case .yellow: "黄"
        case .graphite: "石墨"
        }
    }
    var color: Color {
        switch self {
        case .system: Color.accentColor
        case .blue: Color(red: 0.0, green: 0.478, blue: 1.0)
        case .purple: Color(red: 0.584, green: 0.239, blue: 0.588)
        case .pink: Color(red: 0.969, green: 0.310, blue: 0.620)
        case .red: Color(red: 0.878, green: 0.220, blue: 0.243)
        case .orange: Color(red: 0.969, green: 0.510, blue: 0.106)
        case .green: Color(red: 0.384, green: 0.729, blue: 0.275)
        case .yellow: Color(red: 0.996, green: 0.780, blue: 0.180)
        case .graphite: Color(red: 0.557, green: 0.557, blue: 0.576)
        }
    }
}

enum PreviewMode: String {
    case hidden, hover, locked, peeking
}

enum SourceFilterTarget: Equatable, Hashable, Sendable {
    case application(bundleID: String, displayName: String)
    case unknown

    var displayName: String {
        switch self {
        case let .application(_, name): name.clipDisplayText
        case .unknown: "未知来源"
        }
    }

    var bundleID: String? {
        switch self {
        case let .application(id, _): id
        case .unknown: nil
        }
    }

    init(source: ClipSource) {
        switch source {
        case let .application(id, name): self = .application(bundleID: id, displayName: name)
        case .unknown: self = .unknown
        }
    }

    func matches(_ source: ClipSource) -> Bool {
        switch (self, source) {
        case let (.application(lhs, _), .application(rhs, _)): lhs == rhs
        case (.unknown, .unknown): true
        default: false
        }
    }
}

struct PrototypeClip: Identifiable {
    let id: UUID
    let kind: ClipKind
    let previewTitle: String
    let fullPlainText: String
    let rtfData: Data?
    let htmlData: Data?
    let imagePNGData: Data?
    let thumbnailImage: NSImage?
    let imageMetadata: ImageMetadata?
    let hasAlpha: Bool
    let fileSnapshots: [FileSnapshot]
    let missingFileIndices: IndexSet
    let source: ClipSource
    var isPinned: Bool
    let totalBytes: Int64
    let lastActivityAt: Date
    let pinyinFull: String
    let pinyinInitials: String
    let sourcePinyinFull: String
    let sourcePinyinInitials: String

    var category: ClipFilter {
        switch kind {
        case .plainText, .richText: .text
        case .image: .images
        case .fileList: .files
        }
    }

    var sourceName: String {
        switch source {
        case let .application(_, name): name.clipDisplayText
        case .unknown: "未知来源"
        }
    }

    var displaySummary: String {
        if let meta = imageMetadata {
            let ext = meta.uti.split(separator: ".").last?.uppercased() ?? "IMG"
            return "\(ext)  \(meta.width) × \(meta.height)"
        }
        return previewTitle.clipDisplayText
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
    }
}

struct PrototypeMatch: Identifiable, Equatable {
    enum Channel: String, Equatable {
        case exact, fuzzy, pinyin, initials, source, path

        var fallbackLabel: String {
            switch self {
            case .exact: "正文"
            case .fuzzy: "模糊"
            case .pinyin: "拼音"
            case .initials: "首字母"
            case .source: "应用"
            case .path: "路径"
            }
        }
    }

    let id: UUID
    let kind: ClipKind
    let isPinned: Bool
    let channel: Channel?
    let score: Int
}

@MainActor @Observable
final class PrototypeTelemetry {
    var appIsActive = false
    var frontmostHostName = "—"
    var frontmostHostBundleID: String?
    var keyWindowName = "QuickPanel"
    var previewMode: PreviewMode = .hidden
    var isInteracting = false
    var lastMagnifyRoute = "尚未触发"
    var magnifyEventsDirect = 0
    var magnifyEventsForwarded = 0
    var magnifyEventsGlobalOnly = 0
    var smartMagnifyCount = 0
    var blockedMomentumCount = 0
    var lastEscLayer = "—"
    var lastDecodeSummary = "—"
    var lastScrollCenterError = "—"
    var panelHeight: CGFloat = 0
    var visibleRowsEstimate = "—"
    var imeHasMarkedText = false
    var zoomScalePercent = 100
    var zoomFramingMode = "—"
    var events: [String] = []

    func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let entry = "[\(formatter.string(from: Date()))] \(message)"
        events.insert(entry, at: 0)
        if events.count > 8 { events.removeLast(events.count - 8) }
    }
}

@MainActor @Observable
final class PrototypeStore {
    var clips: [PrototypeClip]
    var thumbnailVariant: ThumbnailVariant = .B
    var extremeAspectCrop: ExtremeAspectCrop = .fit
    var showThumbnailChrome = true
    var highlightVariant: HighlightVariant = .B2
    var appearanceMode: AppearanceMode = .system
    var accentPreset: AccentPreset = .system
    var increasedContrast = false
    var capsuleMaxWidth: CGFloat = 104
    var ephemeralMode = false
    var forwardMagnifyViaLocalMonitor = true

    // Quick Panel runtime state
    var query = ""
    var filter: ClipFilter = .all
    var sourceCapsule: SourceFilterTarget?
    var simulatedHost: SourceFilterTarget = .application(bundleID: "com.microsoft.VSCode", displayName: "Visual Studio Code")
    var realFrontmostHost: SourceFilterTarget?
    var selectedID: UUID?
    var pendingDeletionID: UUID?
    var isKeyboardNavigating = true
    var navigationRevision = 0
    var previewMode: PreviewMode = .hidden
    var previewIsInteracting = false
    var previewFormattedRichText = true
    var previewActiveMatchIndex = 0
    var previewTotalMatches = 0
    var previewMatchesCapped = false
    var previewZoomPercent = 100
    var previewCanZoomIn = true
    var previewCanZoomOut = true
    var previewZoomCommandToken = 0
    var previewZoomCommand: ImageZoomCommand?
    var previewScrollCommandToken = 0
    var previewScrollCommand: PreviewScrollCommand?
    var previewFindJumpToken = 0

    // Computed results
    var hits: [PrototypeMatch] = []
    var counts: [ClipFilter: Int] = [:]
    var slots: [UUID] = []
    var recentSectionID: UUID?
    var parsedQuery = ParsedV11Query(raw: "", freeTerms: [], appValue: nil, appHasEmptyValue: false, appRawSpan: nil)

    let telemetry = PrototypeTelemetry()

    init(clips: [PrototypeClip]) {
        self.clips = clips
        recompute()
    }

    var effectiveHostForShortcut: SourceFilterTarget? {
        ephemeralMode ? realFrontmostHost : simulatedHost
    }

    var activeAccentColor: Color { accentPreset.color }

    var activeSourceDescription: String? {
        if let appValue = parsedQuery.appValue, !appValue.isEmpty {
            return appValue
        }
        return sourceCapsule?.displayName
    }

    var isFreeSearching: Bool { !parsedQuery.freeTerms.isEmpty }
    var isAnyFiltering: Bool { isFreeSearching || sourceCapsule != nil || (parsedQuery.appValue?.isEmpty == false) }

    func clip(for id: UUID) -> PrototypeClip? {
        clips.first { $0.id == id }
    }

    func recompute() {
        let parsed = V11QueryParser.parse(query)
        parsedQuery = parsed

        // Rule from #38: typing app:xxx while capsule exists overrides and clears old capsule.
        if let appVal = parsed.appValue, !appVal.isEmpty, sourceCapsule != nil {
            sourceCapsule = nil
            telemetry.log("手打 app:\(appVal) 覆盖并清除左侧来源胶囊")
        }

        let result = V11SearchEngine.search(
            clips: clips,
            parsed: parsed,
            capsule: sourceCapsule,
            filter: filter
        )
        hits = result.hits
        counts = result.counts

        let searching = !parsed.freeTerms.isEmpty
        slots = hits.lazy.filter { searching || !$0.isPinned }.prefix(9).map(\.id)
        recentSectionID = (!searching && hits.first?.isPinned == true) ? slots.first : nil

        let previous = selectedID
        let survives = previous.map { id in hits.contains { $0.id == id } } ?? false
        if !survives {
            selectedID = slots.first ?? hits.first?.id
            if hits.isEmpty {
                dismissPreview(reason: "无命中结果")
            } else if previewMode == .hover || previewMode == .peeking {
                dismissPreview(reason: "临时预览项移出结果")
            } else if previewMode == .locked {
                // Rule from #39: .locked stays open and follows new selectedID!
                previewActiveMatchIndex = 0
                telemetry.log(".locked 预览跟随新选中项")
            }
        }
        updatePanelMetrics()
    }

    func setSourceCapsuleFromUI(_ target: SourceFilterTarget?) {
        sourceCapsule = target
        // Rule from #38: UI selection strips existing app:... fragment while keeping free terms.
        if let stripped = V11QueryParser.removingAppFilter(from: query), stripped != query {
            query = stripped
        }
        recompute()
        if let target {
            telemetry.log("UI 设定 Source Filter: \(target.displayName)")
        } else {
            telemetry.log("清除 Source Filter")
        }
    }

    func toggleCurrentHostFilter() {
        guard let host = effectiveHostForShortcut else {
            telemetry.log("⌥A 静默忽略：宿主为自身或未知")
            return
        }
        if sourceCapsule == host && parsedQuery.appValue == nil {
            setSourceCapsuleFromUI(nil)
            telemetry.log("⌥A 取消当前应用筛选 (\(host.displayName))")
        } else {
            setSourceCapsuleFromUI(host)
            telemetry.log("⌥A 切入当前应用筛选 (\(host.displayName))")
        }
    }

    func toggleSourceFromFooter(for clip: PrototypeClip) {
        let target = SourceFilterTarget(source: clip.source)
        if sourceCapsule == target && parsedQuery.appValue == nil {
            setSourceCapsuleFromUI(nil)
        } else {
            setSourceCapsuleFromUI(target)
        }
    }

    func dismissPreview(reason: String? = nil) {
        guard previewMode != .hidden else { return }
        previewMode = .hidden
        previewIsInteracting = false
        telemetry.previewMode = .hidden
        telemetry.isInteracting = false
        if let reason { telemetry.log("关闭预览 (\(reason))") }
    }

    func setPreviewMode(_ mode: PreviewMode, reason: String) {
        previewMode = mode
        telemetry.previewMode = mode
        telemetry.log("预览模式 → .\(mode.rawValue) (\(reason))")
    }

    func upgradeHoverToLockedIfNeeded(trigger: String) {
        if previewMode == .hover {
            setPreviewMode(.locked, reason: "主动交互升级: \(trigger)")
        }
    }

    func togglePin(_ id: UUID) {
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[idx].isPinned.toggle()
        telemetry.log(clips[idx].isPinned ? "置顶条目" : "取消置顶")
        recompute()
    }

    func requestDelete(_ id: UUID) {
        guard let clip = clip(for: id) else { return }
        if clip.isPinned {
            pendingDeletionID = id
            telemetry.log("触发置顶删除确认条 (测试 Esc 第 2 层)")
        } else {
            clips.removeAll { $0.id == id }
            telemetry.log("删除普通条目")
            recompute()
        }
    }

    func confirmPendingDeletion() {
        guard let id = pendingDeletionID else { return }
        pendingDeletionID = nil
        clips.removeAll { $0.id == id }
        telemetry.log("确认删除置顶条目")
        recompute()
    }

    func panelSize() -> CGSize {
        let section: CGFloat = recentSectionID == nil ? 0 : 20
        var totalRowsHeight: CGFloat = 0
        for hit in hits {
            let h = thumbnailVariant.rowHeight(kind: hit.kind, selected: selectedID == hit.id, filter: filter)
            totalRowsHeight += h
        }
        let list = min(316, max(110, totalRowsHeight + section + 8))
        let banner: CGFloat = pendingDeletionID != nil ? 28 : 0
        return CGSize(width: 340, height: 62 + list + 26 + banner)
    }

    func updatePanelMetrics() {
        let size = panelSize()
        telemetry.panelHeight = size.height
        let listViewport: CGFloat = min(316, size.height - 88)
        var acc: CGFloat = recentSectionID == nil ? 0 : 20
        var count = 0
        for hit in hits {
            let h = thumbnailVariant.rowHeight(kind: hit.kind, selected: selectedID == hit.id, filter: filter)
            if acc + h * 0.5 <= listViewport {
                count += 1
                acc += h
            } else {
                break
            }
        }
        let imgCount = hits.prefix(count).filter { $0.kind == .image }.count
        telemetry.visibleRowsEstimate = "\(count) 条 (含 \(imgCount) 图)"
    }

    func availableSources() -> [(target: SourceFilterTarget, count: Int)] {
        var countsByTarget: [SourceFilterTarget: Int] = [:]
        var latestByTarget: [SourceFilterTarget: Date] = [:]
        for clip in clips {
            let target = SourceFilterTarget(source: clip.source)
            countsByTarget[target, default: 0] += 1
            if let existing = latestByTarget[target] {
                if clip.lastActivityAt > existing { latestByTarget[target] = clip.lastActivityAt }
            } else {
                latestByTarget[target] = clip.lastActivityAt
            }
        }
        let known = countsByTarget.filter { $0.key != .unknown }
            .sorted { (latestByTarget[$0.key] ?? .distantPast) > (latestByTarget[$1.key] ?? .distantPast) }
            .map { (target: $0.key, count: $0.value) }
        if let unknownCount = countsByTarget[.unknown], unknownCount > 0 {
            return known + [(target: .unknown, count: unknownCount)]
        }
        return known
    }
}

enum ImageZoomCommand: Equatable {
    case zoomIn
    case zoomOut
    case toggleDefaultAnd100
    case resetToDefault
}

enum PreviewScrollCommand: Equatable {
    case lineUp
    case lineDown
    case pageUp
    case pageDown
}
