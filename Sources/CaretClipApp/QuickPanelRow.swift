import CaretClipCore
import SwiftUI

struct QuickPanelRow: View {
    let hit: ClipMatch
    unowned let controller: QuickPanelController
    @State private var loaded: Clip?
    @State private var highlight: (key: RowHighlightCache.Key, row: RowHighlight)?
    @State private var icon: NSImage?
    @State private var thumbnail: PreviewImage?
    @State private var hasMissingFiles = false
    @State private var hovering = false

    private var panel: QuickPanelState { controller.app.panel }
    private var clip: Clip? { loaded?.id == hit.id ? loaded : controller.firstPage[hit.id] }
    private var selected: Bool { panel.selectedID == hit.id }
    private var height: CGFloat { hit.rowHeight(filter: panel.filter) }
    private var showActions: Bool { hovering && selected && !panel.isKeyboardNavigating }

    var body: some View {
        let key = clip == nil ? nil : controller.rowRequest(for: hit)
        let row = highlight?.key == key ? highlight?.row : nil
        HStack(spacing: 5) {
            Button {
                controller.input.send(.click(hit.id))
            } label: {
                HStack(spacing: 5) {
                    leading
                    VStack(alignment: .leading, spacing: 2.5) {
                        title(row)
                            .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                        if hit.kind == .image, let clip {
                            imageDetails(clip, row: row)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    badges(row)
                    if !showActions {
                        if hit.isPinned {
                            Image(systemName: "pin.fill").font(.system(size: 9))
                                .foregroundStyle(selected ? Color.white : .orange)
                                .accessibilityLabel(L10n.string("panel.pinned"))
                        }
                        if let slot = panel.slots.firstIndex(of: hit.id) {
                            Text("⌘\(slot + 1)")
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(selected ? Color.white : .secondary)
                        }
                    }
                }
                .frame(height: height)
                .contentShape(Rectangle())
            }
            if showActions {
                action(.togglePin, name: hit.isPinned ? "panel.unpin" : "panel.pin", shortcut: "⌥P",
                       symbol: hit.isPinned ? "pin.slash.fill" : "pin")
                action(.delete, name: "action.delete", shortcut: "⌥⌫", symbol: "trash")
            }
        }
        .lineLimit(1)
        .foregroundStyle(selected ? Color.white : .primary)
        .padding(.horizontal, 7)
        .frame(height: height)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, 5)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onContinuousHover { phase in
            switch phase {
            case .active:
                hovering = true
                let preview = controller.preview.window
                panel.hover(hit.id, at: NSEvent.mouseLocation, previewFrame: preview.isVisible ? preview.frame : nil)
            case .ended:
                hovering = false
                panel.leaveRow(hit.id)
            }
        }
        .task(id: hit.id) { await load() }
        .task(id: key) {
            guard let key, let clip else {
                highlight = nil
                return
            }
            await controller.highlight(clip, for: key) { highlight = (key, $0) }
        }
        .onDisappear {
            loaded = nil
            highlight = nil
            icon = nil
            thumbnail = nil
            hasMissingFiles = false
            hovering = false
        }
    }

    @ViewBuilder
    private func title(_ row: RowHighlight?) -> some View {
        if let row {
            PanelMatchText(row: row, selected: selected)
                .truncationMode(row.ranges.isEmpty && !row.hasLeadingEllipsis ? .middle : .tail)
        } else {
            Text(clip.map(RowHighlight.title) ?? "…").truncationMode(.middle)
        }
    }

    private func action(_ key: QuickPanelKey, name: String, shortcut: String, symbol: String) -> some View {
        Button { controller.rowAction(key, id: hit.id) } label: {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 18, height: height).contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.string(name))
        .help("\(L10n.string(name)) (\(shortcut))")
    }

    @ViewBuilder
    private var leading: some View {
        if hit.kind == .image {
            RowThumbnail(image: thumbnail, layout: thumbnailLayout, selected: selected)
        } else {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else if hit.kind == .richText {
                    Image(systemName: "doc.richtext.fill").foregroundStyle(selected ? Color.white : .orange)
                } else if hit.kind == .fileList {
                    Image(systemName: clip?.fileSnapshots.first?.isDirectory == true ? "folder.fill" : "doc.fill")
                        .foregroundStyle(selected ? Color.white : .blue)
                } else {
                    Image(systemName: "app")
                }
            }
            .frame(width: 24, height: 18)
        }
    }

    private var thumbnailLayout: ThumbnailLayout {
        ThumbnailLayout(filter: panel.filter, metadata: clip?.imageMetadata, thumbnail: thumbnail)
    }

    private func imageDetails(_ clip: Clip, row: RowHighlight?) -> some View {
        let bytes = ByteCountFormatter.string(fromByteCount: clip.totalPayloadBytes, countStyle: .file)
        return HStack(spacing: 0) {
            Text(bytes + " · ")
            PanelMatchText(clip.source.panelName, ranges: row?.sourceRanges ?? [], selected: selected)
                .truncationMode(.middle)
                .frame(minWidth: 28, alignment: .leading)
                .layoutPriority(-1)
            if thumbnailLayout.isTall {
                Text(" · " + L10n.string("panel.imageTall"))
            } else if thumbnailLayout.isWide {
                Text(" · " + L10n.string("panel.imageWide"))
            }
            if thumbnail?.hasAlpha == true {
                Text(" · " + L10n.string("panel.imageTransparent"))
            }
        }
        .font(.system(size: 10))
        .minimumScaleFactor(0.8)
        .foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
    }

    @ViewBuilder
    private func badges(_ row: RowHighlight?) -> some View {
        if hit.kind == .richText {
            Text("RTF")
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(selected ? Color.white : .orange)
                .padding(.horizontal, 3).padding(.vertical, 1)
                .background(.orange.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
        }
        if hit.kind == .fileList, selected && panel.preview.mode != .hidden ? !controller.preview.missing.isEmpty : hasMissingFiles {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                .accessibilityLabel(L10n.string("panel.unavailable"))
        }
        if hit.kind != .image, let clip, let row, !row.sourceRanges.isEmpty {
            PanelMatchText(clip.source.panelName, ranges: row.sourceRanges, selected: selected)
                .font(.system(size: 9))
                .truncationMode(.middle)
                .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
                .frame(maxWidth: 78)
                .layoutPriority(1)
        }
        if let channel = row == nil ? hit.channel : row?.badge {
            Text(channel.label).font(.system(size: 9)).foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
        }
    }

    private func load() async {
        let app = controller.app
        if clip == nil {
            guard let metadata = try? await app.store.clips(for: [hit]).first, !Task.isCancelled else { return }
            loaded = metadata
        }
        guard let clip, !Task.isCancelled else { return }
        switch hit.kind {
        case .image:
            guard let data = try? await app.store.thumbnail(for: hit.id),
                  let image = try? await PreviewImage.decode(data), !Task.isCancelled else { return }
            thumbnail = image
        case .plainText:
            if case let .application(bundleID, _) = clip.source,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
        case .fileList:
            let missing = await app.files.missingFileIndices(in: clip.fileSnapshots)
            if !Task.isCancelled { hasMissingFiles = !missing.isEmpty }
        case .richText: break
        }
    }
}

private struct RowThumbnail: View {
    let image: PreviewImage?
    let layout: ThumbnailLayout
    let selected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
        Group {
            if let image {
                Image(decorative: image.cgImage, scale: 1)
                    .resizable()
                    .aspectRatio(layout.aspect, contentMode: layout.fillsSlot ? .fill : .fit)
                    .background {
                        if image.hasAlpha { checkerboard }
                    }
            } else {
                Image(systemName: "photo")
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .background(Color.primary.opacity(0.06))
        .clipShape(shape)
        .overlay(shape.strokeBorder(selected ? Color.white.opacity(0.32) : Color.primary.opacity(0.16), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private var checkerboard: some View {
        Canvas { context, size in
            let tile: CGFloat = 4.5
            var dark = Path()
            for row in 0 ..< Int(ceil(size.height / tile)) {
                for column in stride(from: row % 2, to: Int(ceil(size.width / tile)), by: 2) {
                    dark.addRect(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile))
                }
            }
            context.fill(dark, with: .color(.black.opacity(0.11)))
        }
        .background(Color(white: 0.92))
    }
}

private extension ClipMatch.Channel {
    var label: String {
        switch self {
        case .exact: L10n.string("panel.matchContent")
        case .fuzzy: L10n.string("panel.matchFuzzy")
        case .pinyin: L10n.string("panel.matchPinyin")
        case .initials: L10n.string("panel.matchInitials")
        case .source: L10n.string("panel.matchSource")
        case .path: L10n.string("panel.matchPath")
        }
    }
}
