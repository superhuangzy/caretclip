import AppKit
import CaretClipCore
import SwiftUI

// MARK: - App Icon Resolver (real NSWorkspace icons + clean SF Symbol fallback)

enum PrototypeIconResolver {
    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor
    static func icon(for source: ClipSource) -> NSImage? {
        guard case let .application(bundleID, _) = source else { return nil }
        if let cached = cache[bundleID] { return cached }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let img = NSWorkspace.shared.icon(forFile: url.path)
            cache[bundleID] = img
            return img
        }
        return nil
    }

    @MainActor
    static func icon(for target: SourceFilterTarget) -> NSImage? {
        guard case let .application(bundleID, _) = target else { return nil }
        return icon(for: ClipSource.application(bundleID: bundleID, displayName: ""))
    }
}

// MARK: - Highlighted AttributedString Builder (#39)

enum PrototypeAttributedBuilder {
    static func build(
        text: String,
        hasLeadingEllipsis: Bool = false,
        ranges: [Range<String.Index>],
        selected: Bool,
        variant: HighlightVariant,
        colorScheme: ColorScheme,
        increasedContrast: Bool,
        isDimBase: Bool = false
    ) -> AttributedString {
        var result = AttributedString()
        if hasLeadingEllipsis {
            var ellipsis = AttributedString("…")
            ellipsis.foregroundColor = selected ? Color.white.opacity(0.6) : Color.secondary.opacity(0.75)
            result.append(ellipsis)
        }
        var main = AttributedString(text)
        if isDimBase {
            main.foregroundColor = selected ? Color.white.opacity(0.82) : Color.secondary
        }

        for r in ranges {
            guard let lo = AttributedString.Index(r.lowerBound, within: main),
                  let hi = AttributedString.Index(r.upperBound, within: main),
                  lo < hi else { continue }
            var container = AttributeContainer()
            container.font = .system(size: 12.5, weight: .semibold)
            if selected {
                switch variant {
                case .A:
                    container.backgroundColor = Color.black.opacity(0.30)
                    container.foregroundColor = Color.white
                case .B1:
                    container.backgroundColor = Color(red: 1.0, green: 0.902, blue: 0.361) // #FFE65C
                    container.foregroundColor = Color(red: 0.06, green: 0.06, blue: 0.07)
                case .B2:
                    container.backgroundColor = Color.white.opacity(0.90)
                    container.foregroundColor = Color(red: 0.06, green: 0.06, blue: 0.07)
                case .antiPattern:
                    container.backgroundColor = Color.white.opacity(0.25)
                    container.foregroundColor = Color.white
                }
            } else {
                container.backgroundColor = colorScheme == .dark
                    ? Color.yellow.opacity(0.28)
                    : Color.yellow.opacity(0.35)
                container.foregroundColor = Color.primary
            }
            if increasedContrast {
                container.underlineStyle = .single
            }
            main[lo ..< hi].mergeAttributes(container)
        }
        result.append(main)
        return result
    }

    static func buildCompact(
        text: String,
        ranges: [Range<String.Index>],
        fontSize: CGFloat,
        selected: Bool,
        variant: HighlightVariant,
        colorScheme: ColorScheme,
        increasedContrast: Bool
    ) -> AttributedString {
        var main = AttributedString(text)
        for r in ranges {
            guard let lo = AttributedString.Index(r.lowerBound, within: main),
                  let hi = AttributedString.Index(r.upperBound, within: main),
                  lo < hi else { continue }
            var container = AttributeContainer()
            container.font = .system(size: fontSize, weight: .semibold)
            if selected {
                switch variant {
                case .A:
                    container.backgroundColor = Color.black.opacity(0.30)
                    container.foregroundColor = Color.white
                case .B1:
                    container.backgroundColor = Color(red: 1.0, green: 0.902, blue: 0.361)
                    container.foregroundColor = Color(red: 0.06, green: 0.06, blue: 0.07)
                case .B2:
                    container.backgroundColor = Color.white.opacity(0.90)
                    container.foregroundColor = Color(red: 0.06, green: 0.06, blue: 0.07)
                case .antiPattern:
                    container.backgroundColor = Color.white.opacity(0.25)
                    container.foregroundColor = Color.white
                }
            } else {
                container.backgroundColor = colorScheme == .dark
                    ? Color.yellow.opacity(0.30)
                    : Color.yellow.opacity(0.38)
                container.foregroundColor = Color.primary
            }
            if increasedContrast {
                container.underlineStyle = .single
            }
            main[lo ..< hi].mergeAttributes(container)
        }
        return main
    }
}

// MARK: - Search Field with IME Guard & Empty Backspace Capsule Removal (#38)

struct PrototypeSearchFieldRepresentable: NSViewRepresentable {
    unowned let controller: PrototypeController
    let query: String
    let hasCapsule: Bool

    func makeNSView(context _: Context) -> NSTextField {
        controller.makeSearchField()
    }

    func updateNSView(_ field: NSTextField, context _: Context) {
        if controller.searchEditor?.hasMarkedText() != true, field.stringValue != query {
            field.stringValue = query
        }
        field.placeholderString = hasCapsule ? "在此来源内搜索…" : "搜索剪贴板历史，或输入 app:来源…"
    }
}

// MARK: - Compact Native NSMenu Source Filter Trigger (#38)

struct SourceMenuTriggerView: NSViewRepresentable {
    unowned let controller: PrototypeController
    let isActive: Bool
    let accentNSColor: NSColor

    func makeNSView(context _: Context) -> SourceMenuButton {
        let btn = SourceMenuButton()
        btn.controller = controller
        return btn
    }

    func updateNSView(_ btn: SourceMenuButton, context _: Context) {
        btn.controller = controller
        btn.updateAppearance(isActive: isActive, accent: accentNSColor)
    }
}

final class SourceMenuButton: NSButton {
    weak var controller: PrototypeController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        title = ""
        imagePosition = .imageOnly
        target = self
        action = #selector(openMenu)
        toolTip = "按 Clip Source 筛选 (⌥A 仅看当前前台应用)"
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    func updateAppearance(isActive: Bool, accent: NSColor) {
        let symbolName = isActive ? "line.3.horizontal.decrease.circle.fill" : "app.badge"
        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: isActive ? .semibold : .regular)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Source Filter")?.withSymbolConfiguration(cfg)
        image = img
        contentTintColor = isActive ? accent : .secondaryLabelColor
    }

    @objc private func openMenu() {
        guard let controller else { return }
        let store = controller.store
        let menu = NSMenu()

        // Top pinned item: "仅看当前前台应用" (if valid host)
        if let host = store.effectiveHostForShortcut {
            let item = NSMenuItem(title: "仅看当前前台应用：\(host.displayName)", action: #selector(pickHost(_:)), keyEquivalent: "")
            item.target = self
            item.state = (store.sourceCapsule == host && store.parsedQuery.appValue == nil) ? .on : .off
            if let icon = PrototypeIconResolver.icon(for: host) {
                let copy = icon.copy() as? NSImage
                copy?.size = NSSize(width: 14, height: 14)
                item.image = copy
            }
            menu.addItem(item)
            menu.addItem(.separator())
        }

        let allItem = NSMenuItem(title: "全部来源", action: #selector(pickAll), keyEquivalent: "")
        allItem.target = self
        allItem.state = (store.sourceCapsule == nil && store.parsedQuery.appValue == nil) ? .on : .off
        menu.addItem(allItem)

        let sources = store.availableSources()
        let known = sources.filter { $0.target != .unknown }
        let unknown = sources.first { $0.target == .unknown }

        if !known.isEmpty {
            menu.addItem(.separator())
            for entry in known {
                let item = NSMenuItem(title: "\(entry.target.displayName)  (\(entry.count))", action: #selector(pickSource(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = entry.target
                item.state = (store.sourceCapsule == entry.target && store.parsedQuery.appValue == nil) ? .on : .off
                if let icon = PrototypeIconResolver.icon(for: entry.target) {
                    let copy = icon.copy() as? NSImage
                    copy?.size = NSSize(width: 14, height: 14)
                    item.image = copy
                } else {
                    item.image = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil)
                }
                menu.addItem(item)
            }
        }
        if let unknown {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "未知来源  (\(unknown.count))", action: #selector(pickUnknown), keyEquivalent: "")
            item.target = self
            item.state = (store.sourceCapsule == .unknown && store.parsedQuery.appValue == nil) ? .on : .off
            item.image = NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: nil)
            menu.addItem(item)
        }

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
    }

    @objc private func pickHost(_: Any?) {
        controller?.store.toggleCurrentHostFilter()
        controller?.focusSearchField()
    }

    @objc private func pickAll() {
        controller?.store.setSourceCapsuleFromUI(nil)
        controller?.focusSearchField()
    }

    @objc private func pickSource(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SourceFilterTarget else { return }
        controller?.store.setSourceCapsuleFromUI(target)
        controller?.focusSearchField()
    }

    @objc private func pickUnknown() {
        controller?.store.setSourceCapsuleFromUI(.unknown)
        controller?.focusSearchField()
    }
}

// MARK: - Main Quick Panel View (340 pt)

struct PrototypeQuickPanelView: View {
    private struct ScrollTarget: Equatable {
        let id: UUID?
        let revision: Int
    }

    unowned let controller: PrototypeController
    @Environment(\.colorScheme) private var colorScheme
    @State private var footerHovering = false

    private var store: PrototypeStore { controller.store }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            filterBar
            historyList
            if let id = store.pendingDeletionID {
                confirmDeletionBar(id)
            }
            footerBar
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
    }

    // MARK: Search Bar with Manual Single Source Capsule

    private var searchBar: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 12.5))

            if let capsule = store.sourceCapsule {
                sourceCapsuleView(capsule)
            }

            PrototypeSearchFieldRepresentable(
                controller: controller,
                query: store.query,
                hasCapsule: store.sourceCapsule != nil
            )
            .frame(height: 22)

            if !store.query.isEmpty || store.sourceCapsule != nil {
                Button {
                    if !store.query.isEmpty {
                        store.query = ""
                        store.recompute()
                    } else {
                        store.setSourceCapsuleFromUI(nil)
                    }
                    controller.focusSearchField()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
    }

    private func sourceCapsuleView(_ target: SourceFilterTarget) -> some View {
        HStack(spacing: 3) {
            if let img = PrototypeIconResolver.icon(for: target) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
            } else {
                Image(systemName: target == .unknown ? "questionmark.app" : "app.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(store.activeAccentColor)
            }
            Text(target.displayName)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Button {
                store.setSourceCapsuleFromUI(nil)
                controller.focusSearchField()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 12)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 21)
        .frame(maxWidth: store.capsuleMaxWidth)
        .background(store.activeAccentColor.opacity(0.16), in: Capsule())
        .overlay(Capsule().strokeBorder(store.activeAccentColor.opacity(0.35), lineWidth: 0.5))
        .foregroundStyle(colorScheme == .dark ? .white : .primary)
    }

    // MARK: Filter Bar + Trailing Source Filter Trigger + Dynamic Counts

    private var filterBar: some View {
        let sourceActive = store.sourceCapsule != nil || (store.parsedQuery.appValue?.isEmpty == false)
        return HStack(spacing: 2.5) {
            ForEach(ClipFilter.allCases, id: \.self) { filter in
                let active = store.filter == filter
                Button {
                    store.filter = filter
                    store.recompute()
                    controller.focusSearchField()
                } label: {
                    HStack(spacing: 2.5) {
                        if filter == .pinned {
                            Image(systemName: "pin.fill").font(.system(size: 8))
                        }
                        Text(filterLabel(filter))
                    }
                    .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                    .padding(.horizontal, 5.5)
                    .frame(height: 19)
                    .background(active ? store.activeAccentColor.opacity(0.18) : .clear, in: Capsule())
                    .foregroundStyle(active ? store.activeAccentColor : .secondary)
                }
            }
            Spacer(minLength: 2)
            SourceMenuTriggerView(
                controller: controller,
                isActive: sourceActive,
                accentNSColor: NSColor(store.activeAccentColor)
            )
            .frame(width: 20, height: 19)
            .background(sourceActive ? store.activeAccentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 4))

            Text("\(store.counts[store.filter, default: 0])")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 16, alignment: .trailing)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 9)
        .padding(.bottom, 5)
        .frame(height: 26)
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }

    private func filterLabel(_ filter: ClipFilter) -> String {
        switch filter {
        case .all: "全部"
        case .text: "文本"
        case .images: "图片"
        case .files: "文件"
        case .pinned: "已置顶"
        }
    }

    // MARK: History List

    @ViewBuilder
    private var historyList: some View {
        if store.hits.isEmpty {
            VStack(spacing: 6) {
                if let src = store.activeSourceDescription, !store.isFreeSearching {
                    if store.filter == .all {
                        Text("暂无来自「\(src)」的记录")
                            .fontWeight(.medium)
                        Text("按 Esc 清除来源筛选")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("当前筛选下暂无记录")
                            .fontWeight(.medium)
                        Text("来源「\(src)」× 分类「\(filterLabel(store.filter))」")
                            .foregroundStyle(.secondary)
                    }
                } else if let appVal = store.parsedQuery.appValue, !appVal.isEmpty {
                    Text("未找到来自「\(appVal)」的匹配记录")
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text("按 Esc 清空搜索")
                        .foregroundStyle(.secondary)
                } else if store.isFreeSearching {
                    Text("未找到「\(store.query.clipDisplayText)」相关记录")
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text("按 Esc 清空搜索")
                        .foregroundStyle(.secondary)
                } else {
                    Text("当前分类暂无记录")
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.hits) { hit in
                            VStack(spacing: 0) {
                                if store.recentSectionID == hit.id {
                                    HStack {
                                        Rectangle().frame(height: 0.5)
                                        Text("最近历史").fixedSize()
                                        Rectangle().frame(height: 0.5)
                                    }
                                    .foregroundStyle(.tertiary)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .padding(.horizontal, 10)
                                    .frame(height: 20)
                                }
                                if let clip = store.clip(for: hit.id) {
                                    PrototypePanelRow(hit: hit, clip: clip, controller: controller)
                                }
                            }
                            .id(hit.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: ScrollTarget(id: store.isKeyboardNavigating ? store.selectedID : nil, revision: store.navigationRevision)) { _, target in
                    guard let id = target.id else { return }
                    let anchor: UnitPoint? = id == store.hits.first?.id ? .top : id == store.hits.last?.id ? .bottom : nil
                    proxy.scrollTo(id, anchor: anchor)
                }
            }
        }
    }

    // MARK: Pinned Deletion Confirm Bar (Esc Layer 2 test)

    private func confirmDeletionBar(_ id: UUID) -> some View {
        HStack {
            Text("确认删除已置顶条目？")
            Spacer()
            Button("取消") {
                if store.pendingDeletionID == id {
                    store.pendingDeletionID = nil
                    store.updatePanelMetrics()
                }
            }
            Button("删除") {
                if store.pendingDeletionID == id {
                    store.confirmPendingDeletion()
                }
            }
            .foregroundStyle(.red)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.red.opacity(0.08))
    }

    // MARK: Footer (dynamic ␣ / ⌘Y preview hint + clickable highlighted Source Name)

    private var footerBar: some View {
        let selectedClip = store.selectedID.flatMap { store.clip(for: $0) }
        let previewHint = store.query.isEmpty ? "␣ 预览" : "⌘Y 预览"
        let sourceName = selectedClip?.sourceName ?? ""
        let sourceRanges: [Range<String.Index>] = {
            guard !store.parsedQuery.freeTerms.isEmpty, !sourceName.isEmpty else { return [] }
            return HighlightAligner.alignAll(terms: store.parsedQuery.freeTerms, in: sourceName).0
        }()

        return HStack(spacing: 8) {
            Text("↵ 粘贴")
            Text("⇧↵ 纯文本")
            Text(previewHint)
                .foregroundStyle(!store.query.isEmpty ? store.activeAccentColor : .secondary)
            Text("⌥A 同应用")
            Spacer(minLength: 4)
            if let selectedClip {
                Button {
                    store.toggleSourceFromFooter(for: selectedClip)
                    controller.focusSearchField()
                } label: {
                    Group {
                        if !sourceRanges.isEmpty {
                            Text(PrototypeAttributedBuilder.buildCompact(
                                text: sourceName,
                                ranges: sourceRanges,
                                fontSize: 10,
                                selected: false,
                                variant: store.highlightVariant,
                                colorScheme: colorScheme,
                                increasedContrast: store.increasedContrast
                            ))
                        } else {
                            Text(sourceName)
                        }
                    }
                    .underline(footerHovering)
                    .foregroundStyle(footerHovering ? store.activeAccentColor : .secondary)
                    .truncationMode(.middle)
                }
                .onHover { footerHovering = $0 }
                .layoutPriority(-1)
                .help("点击筛选来自「\(sourceName)」的记录")
            }
        }
        .font(.system(size: 10))
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .overlay(alignment: .top) { Divider().opacity(0.55) }
    }
}

// MARK: - Single Row View (Supports Variants A/B/C/D + Highlight Variants + Simplified Badges)

struct PrototypePanelRow: View {
    let hit: PrototypeMatch
    let clip: PrototypeClip
    unowned let controller: PrototypeController
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    private var store: PrototypeStore { controller.store }
    private var selected: Bool { store.selectedID == hit.id }
    private var showActions: Bool { hovering && selected && !store.isKeyboardNavigating }
    private var rowHeight: CGFloat {
        store.thumbnailVariant.rowHeight(kind: hit.kind, selected: selected, filter: store.filter)
    }

    var body: some View {
        let presentation = HighlightAligner.buildRowPresentation(
            clip: clip,
            match: hit,
            freeTerms: store.parsedQuery.freeTerms
        )

        HStack(spacing: 6) {
            Button {
                controller.clickRow(hit.id)
            } label: {
                if hit.kind == .image, rowHeight >= 44 {
                    tallImageRowContent(presentation: presentation)
                } else {
                    compactRowContent(presentation: presentation)
                }
            }
            if showActions {
                Button { store.togglePin(hit.id) } label: {
                    Image(systemName: hit.isPinned ? "pin.slash.fill" : "pin")
                        .font(.system(size: 11))
                        .frame(width: 18, height: 24)
                }
                Button { store.requestDelete(hit.id) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .frame(width: 18, height: 24)
                }
            }
        }
        .foregroundStyle(selected ? Color.white : .primary)
        .padding(.horizontal, 7)
        .frame(height: rowHeight)
        .background(selected ? store.activeAccentColor : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 5)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                controller.hoverRow(hit.id, at: NSEvent.mouseLocation)
            case .ended:
                hovering = false
                controller.leaveRow(hit.id)
            }
        }
    }

    private func compactRowContent(presentation: RowHighlightPresentation) -> some View {
        let thumbSize = hit.kind == .image
            ? store.thumbnailVariant.thumbnailSize(selected: selected, filter: store.filter)
            : CGSize(width: 24, height: 18)

        return HStack(spacing: 6) {
            leadingVisual(size: thumbSize)
            rowTitleText(presentation: presentation)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailingBadges(presentation: presentation)
            if !showActions {
                pinAndSlot
            }
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
    }

    private func tallImageRowContent(presentation: RowHighlightPresentation) -> some View {
        let thumbSize = store.thumbnailVariant.thumbnailSize(selected: selected, filter: store.filter)
        let bytesText = ByteCountFormatter.string(fromByteCount: clip.totalBytes, countStyle: .file)
        let aspectNote: String = {
            guard let m = clip.imageMetadata else { return "" }
            let r = Double(m.height) / max(1, Double(m.width))
            if r > 1.6 { return " · 长图" }
            if Double(m.width) / max(1, Double(m.height)) > 2.6 { return " · 超宽" }
            if clip.hasAlpha { return " · 透明" }
            return ""
        }()

        return HStack(spacing: 8) {
            leadingVisual(size: thumbSize)
            VStack(alignment: .leading, spacing: 2.5) {
                rowTitleText(presentation: presentation)
                Text("\(bytesText) · \(clip.sourceName)\(aspectNote)")
                    .font(.system(size: 10))
                    .foregroundStyle(selected ? Color.white.opacity(0.78) : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailingBadges(presentation: presentation)
            if !showActions {
                pinAndSlot
            }
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func rowTitleText(presentation: RowHighlightPresentation) -> some View {
        if !presentation.ranges.isEmpty || presentation.hasLeadingEllipsis {
            Text(PrototypeAttributedBuilder.build(
                text: presentation.text,
                hasLeadingEllipsis: presentation.hasLeadingEllipsis,
                ranges: presentation.ranges,
                selected: selected,
                variant: store.highlightVariant,
                colorScheme: colorScheme,
                increasedContrast: store.increasedContrast
            ))
            .font(.system(size: 12.5, weight: selected ? .medium : .regular))
            .lineLimit(1)
            .truncationMode(presentation.truncationMode)
        } else {
            Text(presentation.text)
                .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(presentation.truncationMode)
        }
    }

    @ViewBuilder
    private func leadingVisual(size: CGSize) -> some View {
        if hit.kind == .image, let thumb = clip.thumbnailImage {
            ThumbnailBoxView(
                image: thumb,
                metadata: clip.imageMetadata,
                hasAlpha: clip.hasAlpha,
                size: size,
                selected: selected,
                extremeCrop: store.extremeAspectCrop,
                showChrome: store.showThumbnailChrome
            )
        } else if let icon = PrototypeIconResolver.icon(for: clip.source), hit.kind == .plainText {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 18)
        } else {
            Group {
                switch hit.kind {
                case .image: Image(systemName: "photo")
                case .plainText: Image(systemName: "doc.text")
                case .richText: Image(systemName: "doc.richtext.fill").foregroundStyle(selected ? Color.white : .orange)
                case .fileList:
                    Image(systemName: clip.fileSnapshots.first?.isDirectory == true ? "folder.fill" : "doc.fill")
                        .foregroundStyle(selected ? Color.white : .blue)
                }
            }
            .frame(width: 24, height: 18)
        }
    }

    @ViewBuilder
    private func trailingBadges(presentation: RowHighlightPresentation) -> some View {
        if hit.kind == .richText {
            Text("RTF")
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(selected ? Color.white : .orange)
                .padding(.horizontal, 3)
                .padding(.vertical, 1)
                .background(.orange.opacity(selected ? 0.35 : 0.2), in: RoundedRectangle(cornerRadius: 3))
        }
        if hit.kind == .fileList, !clip.missingFileIndices.isEmpty {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.yellow)
        }
        if presentation.showPathBadge {
            Text("路径")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background((selected ? Color.black.opacity(0.22) : Color.secondary.opacity(0.12)), in: RoundedRectangle(cornerRadius: 3))
        }
        if let srcText = presentation.sourceBadgeText {
            Group {
                if !presentation.sourceBadgeRanges.isEmpty {
                    Text(PrototypeAttributedBuilder.buildCompact(
                        text: srcText,
                        ranges: presentation.sourceBadgeRanges,
                        fontSize: 9,
                        selected: selected,
                        variant: store.highlightVariant,
                        colorScheme: colorScheme,
                        increasedContrast: store.increasedContrast
                    ))
                } else {
                    Text(srcText)
                }
            }
            .font(.system(size: 9, weight: .medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 76, alignment: .trailing)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background((selected ? Color.black.opacity(0.2) : Color.secondary.opacity(0.12)), in: RoundedRectangle(cornerRadius: 3))
        }
        if let fallback = presentation.fallbackChannelBadge {
            Text(fallback)
                .font(.system(size: 9))
                .foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
        }
    }

    @ViewBuilder
    private var pinAndSlot: some View {
        if hit.isPinned {
            Image(systemName: "pin.fill")
                .font(.system(size: 9))
                .foregroundStyle(selected ? Color.white : .orange)
        }
        if let slot = store.slots.firstIndex(of: hit.id) {
            Text("⌘\(slot + 1)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(selected ? Color.white : .secondary)
        }
    }
}

// MARK: - Thumbnail Box with Extreme Aspect Handling, 0.5pt Border & Alpha Mini-Checkerboard

struct ThumbnailBoxView: View {
    let image: NSImage
    let metadata: ImageMetadata?
    let hasAlpha: Bool
    let size: CGSize
    let selected: Bool
    let extremeCrop: ExtremeAspectCrop
    let showChrome: Bool

    private var aspect: Double {
        guard let m = metadata, m.height > 0 else { return 1.0 }
        return Double(m.width) / Double(m.height)
    }

    private var isExtremePortrait: Bool { aspect < 0.5 }
    private var isExtremeWide: Bool { aspect > 2.5 }

    var body: some View {
        let radius: CGFloat = size.height >= 36 ? 4.5 : 3
        ZStack {
            if showChrome {
                if hasAlpha {
                    MiniCheckerboardView(tile: 4.5)
                } else if isExtremePortrait || isExtremeWide {
                    Color.primary.opacity(selected ? 0.16 : 0.06)
                }
            }

            if isExtremePortrait {
                if extremeCrop == .topFill {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size.width, height: size.height, alignment: .top)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                }
            } else if isExtremeWide {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
            } else {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            if showChrome {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(selected ? Color.white.opacity(0.32) : Color.primary.opacity(0.16), lineWidth: 0.5)
            }
        }
    }
}

struct MiniCheckerboardView: View {
    let tile: CGFloat

    var body: some View {
        Canvas { ctx, size in
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for r in 0 ..< rows {
                for c in 0 ..< cols {
                    let isDark = (r + c) % 2 == 0
                    let rect = CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)
                    ctx.fill(Path(rect), with: .color(Color.primary.opacity(isDark ? 0.11 : 0.035)))
                }
            }
        }
    }
}

// MARK: - Side Preview Panel View (348 × 280..410 pt)

struct PrototypePreviewView: View {
    unowned let controller: PrototypeController
    @Environment(\.colorScheme) private var colorScheme
    @State private var decodedImage: PrototypeImageDecoder.DecodedPreviewImage?
    @State private var decodedClipID: UUID?
    @State private var textDocument = NSAttributedString()
    @State private var textDocToken = ""
    @State private var textMatchRanges: [NSRange] = []

    private var store: PrototypeStore { controller.store }
    private var clip: PrototypeClip? { store.selectedID.flatMap { store.clip(for: $0) } }

    var body: some View {
        if store.previewMode != .hidden, let clip {
            VStack(spacing: 0) {
                header(for: clip)
                Divider()
                content(for: clip)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                footer(for: clip)
            }
            .font(.system(size: 11))
            .task(id: "\(clip.id.uuidString)-\(store.previewFormattedRichText)") {
                await prepareDocumentOrImage(for: clip)
            }
            .onChange(of: store.parsedQuery.freeTerms) { _, _ in
                recomputeTextMatches()
            }
            .onDisappear {
                decodedImage = nil
                decodedClipID = nil
            }
        } else {
            Color.clear
        }
    }

    private func kindTitle(_ kind: ClipKind) -> String {
        switch kind {
        case .plainText: "纯文本"
        case .richText: "富文本"
        case .fileList: "文件"
        case .image: "图片"
        }
    }

    private func header(for clip: PrototypeClip) -> some View {
        HStack(spacing: 6) {
            Text(kindTitle(clip.kind))
                .fontWeight(.semibold)
                .lineLimit(1)

            Spacer(minLength: 4)

            if clip.kind == .richText {
                Picker("", selection: Binding(
                    get: { store.previewFormattedRichText },
                    set: { store.previewFormattedRichText = $0 }
                )) {
                    Text("富文本").tag(true)
                    Text("纯文本").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .fixedSize()
            }

            if clip.kind != .image, store.previewTotalMatches > 0 {
                matchNavigator
            }

            if clip.kind == .image, let meta = clip.imageMetadata {
                Text("\(meta.width) × \(meta.height)")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                imageZoomMicroControl
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
    }

    private var matchNavigator: some View {
        let totalLabel = store.previewMatchesCapped ? "\(store.previewTotalMatches)+" : "\(store.previewTotalMatches)"
        return HStack(spacing: 3) {
            Text("\(store.previewActiveMatchIndex + 1)/\(totalLabel)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Button { controller.jumpPreviewMatch(forward: false) } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
            .help("上一处命中 (⇧⌘G)")
            Button { controller.jumpPreviewMatch(forward: true) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
            .help("下一处命中 (⌘G)")
        }
    }

    private var imageZoomMicroControl: some View {
        HStack(spacing: 2) {
            Button { controller.sendImageZoom(.zoomOut) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
            .disabled(!store.previewCanZoomOut)
            .opacity(store.previewCanZoomOut ? 1 : 0.38)
            .help("缩小 (⌘-)")

            Button { controller.sendImageZoom(.toggleDefaultAnd100) } label: {
                Text("\(store.previewZoomPercent)%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .frame(minWidth: 36, minHeight: 18)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
            .help("在默认适配与 100% 物理像素间切换 (⌘0 / 双击)")

            Button { controller.sendImageZoom(.zoomIn) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9.5, weight: .semibold))
                    .frame(width: 18, height: 18)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
            .disabled(!store.previewCanZoomIn)
            .opacity(store.previewCanZoomIn ? 1 : 0.38)
            .help("放大 (⌘=)")
        }
    }

    @ViewBuilder
    private func content(for clip: PrototypeClip) -> some View {
        if clip.kind == .image {
            if let decoded = decodedImage, decodedClipID == clip.id {
                PrototypeImageZoomView(
                    clipID: clip.id,
                    decoded: decoded,
                    zoomCommandToken: store.previewZoomCommandToken,
                    zoomCommand: store.previewZoomCommand,
                    scrollCommandToken: store.previewScrollCommandToken,
                    scrollCommand: store.previewScrollCommand,
                    onRegisterScrollView: { controller.previewImageScrollView = $0 },
                    onZoomMetricsChanged: { pct, canIn, canOut, framing in
                        store.previewZoomPercent = pct
                        store.previewCanZoomIn = canIn
                        store.previewCanZoomOut = canOut
                        store.telemetry.zoomScalePercent = pct
                        store.telemetry.zoomFramingMode = framing
                    },
                    onInteractionChanged: { active in
                        controller.setPreviewInteracting(active)
                    },
                    onUserActivelyInteracted: { trigger in
                        store.upgradeHoverToLockedIfNeeded(trigger: trigger)
                    },
                    onMagnifyEvent: { route, isSmart in
                        controller.recordMagnifyRoute(route, isSmart: isSmart)
                    },
                    onMomentumBlocked: {
                        store.telemetry.blockedMomentumCount += 1
                    }
                )
            } else {
                ProgressView().controlSize(.small)
            }
        } else {
            PrototypeTextPreviewView(
                documentToken: textDocToken,
                attributedText: textDocument,
                matchRanges: textMatchRanges,
                activeMatchIndex: store.previewActiveMatchIndex,
                freeQueryKey: store.parsedQuery.freeTerms.joined(separator: "\u{1F}"),
                findJumpToken: store.previewFindJumpToken,
                scrollCommandToken: store.previewScrollCommandToken,
                scrollCommand: store.previewScrollCommand,
                onRegisterTextView: { controller.previewTextView = $0 },
                onScrollErrorMeasured: { info in
                    store.telemetry.lastScrollCenterError = info
                }
            )
        }
    }

    private func footer(for clip: PrototypeClip) -> some View {
        let sourceName = clip.sourceName
        let sourceRanges: [Range<String.Index>] = {
            guard !store.parsedQuery.freeTerms.isEmpty else { return [] }
            return HighlightAligner.alignAll(terms: store.parsedQuery.freeTerms, in: sourceName).0
        }()
        return HStack {
            if !sourceRanges.isEmpty {
                Text(PrototypeAttributedBuilder.buildCompact(
                    text: sourceName,
                    ranges: sourceRanges,
                    fontSize: 10.5,
                    selected: false,
                    variant: store.highlightVariant,
                    colorScheme: colorScheme,
                    increasedContrast: store.increasedContrast
                ))
                .lineLimit(1)
                .truncationMode(.middle)
            } else {
                Text(sourceName).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: clip.totalBytes, countStyle: .file))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 26)
    }

    private func prepareDocumentOrImage(for clip: PrototypeClip) async {
        if clip.kind == .image {
            guard let png = clip.imagePNGData else { return }
            let result = await Task.detached(priority: .userInitiated) {
                PrototypeImageDecoder.decode(png)
            }.value
            guard !Task.isCancelled, let result else { return }
            decodedClipID = clip.id
            decodedImage = result
            store.previewTotalMatches = 0
            store.previewMatchesCapped = false
            store.telemetry.lastDecodeSummary = String(
                format: "%dx%d · %.1f ms · %@%@",
                Int(result.decodedPixelSize.width),
                Int(result.decodedPixelSize.height),
                result.elapsedMs,
                result.pathUsed,
                result.hasAlpha ? " · Alpha" : ""
            )
            store.telemetry.log("图像解码 \(store.telemetry.lastDecodeSummary)")
        } else {
            let formatted = store.previewFormattedRichText
            let rendered = renderTextClip(clip, formatted: formatted)
            textDocument = rendered
            textDocToken = "\(clip.id.uuidString)-\(formatted)"
            recomputeTextMatches()
        }
    }

    private func recomputeTextMatches() {
        let terms = store.parsedQuery.freeTerms
        guard !terms.isEmpty else {
            textMatchRanges = []
            store.previewTotalMatches = 0
            store.previewMatchesCapped = false
            store.previewActiveMatchIndex = 0
            return
        }
        let plain = textDocument.string
        let (ranges, capped) = HighlightAligner.alignAll(terms: terms, in: plain, allowPrefixFallbackOnly: true, cap: 1_000)
        textMatchRanges = HighlightAligner.nsRanges(from: ranges, in: plain)
        store.previewTotalMatches = textMatchRanges.count
        store.previewMatchesCapped = capped
        store.previewActiveMatchIndex = 0
    }

    private func renderTextClip(_ clip: PrototypeClip, formatted: Bool) -> NSAttributedString {
        if clip.kind == .fileList {
            let out = NSMutableAttributedString()
            for (idx, file) in clip.fileSnapshots.enumerated() {
                let missing = clip.missingFileIndices.contains(idx)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: missing ? NSColor.secondaryLabelColor : NSColor.labelColor,
                ]
                if missing {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                out.append(NSAttributedString(string: file.displayName.clipDisplayText, attributes: attrs))
                if missing {
                    out.append(NSAttributedString(string: "  文件不存在", attributes: [
                        .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                        .foregroundColor: NSColor.systemOrange,
                    ]))
                }
                out.append(NSAttributedString(string: "\n\(file.path.clipDisplayText)\n\n", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]))
            }
            return out
        }
        if formatted, clip.kind == .richText, let rtf = clip.rtfData,
           let rich = NSAttributedString(rtf: rtf, documentAttributes: nil)
        {
            let mutable = NSMutableAttributedString(attributedString: rich)
            mutable.mutableString.replaceOccurrences(of: "[\u{FFFC}\u{200C}\u{200B}]", with: "", options: .regularExpression,
                                                     range: NSRange(location: 0, length: mutable.length))
            return mutable
        }
        return NSAttributedString(string: clip.fullPlainText.clipDisplayText, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ])
    }
}
