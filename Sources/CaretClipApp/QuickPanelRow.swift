import CaretClipCore
import SwiftUI

struct QuickPanelRow: View {
    let hit: ClipMatch
    unowned let controller: QuickPanelController
    @State private var loaded: Clip?
    @State private var icon: NSImage?
    @State private var hasMissingFiles = false
    @State private var hovering = false

    private var panel: QuickPanelState { controller.app.panel }
    private var clip: Clip? { loaded ?? controller.firstPage[hit.id] }
    private var selected: Bool { panel.selectedID == hit.id }
    private var showActions: Bool { hovering && selected && !panel.isKeyboardNavigating }

    var body: some View {
        let height = hit.rowHeight(filter: panel.filter)
        HStack(spacing: 5) {
            Button {
                controller.input.send(.click(hit.id))
            } label: {
                HStack(spacing: 5) {
                    leading.frame(width: 24, height: 18)
                    Text(title)
                        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    badges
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
        .onDisappear {
            loaded = nil
            icon = nil
        }
    }

    private var title: String {
        guard let clip else { return "…" }
        if let metadata = clip.imageMetadata {
            return "\(metadata.uti.split(separator: ".").last?.uppercased() ?? "")  \(metadata.width) × \(metadata.height)"
        }
        return clip.previewTitle.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private func action(_ key: QuickPanelKey, name: String, shortcut: String, symbol: String) -> some View {
        Button { controller.rowAction(key, id: hit.id) } label: {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 18, height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel(L10n.string(name))
        .help("\(L10n.string(name)) (\(shortcut))")
    }

    @ViewBuilder
    private var leading: some View {
        if let icon {
            if hit.kind == .image {
                Image(nsImage: icon).resizable().scaledToFill().frame(width: 24, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(nsImage: icon).resizable().scaledToFit()
            }
        } else {
            switch hit.kind {
            case .image: Image(systemName: "photo")
            case .plainText: Image(systemName: "app")
            case .richText: Image(systemName: "doc.richtext.fill").foregroundStyle(selected ? Color.white : .orange)
            case .fileList:
                Image(systemName: clip?.fileSnapshots.first?.isDirectory == true ? "folder.fill" : "doc.fill")
                    .foregroundStyle(selected ? Color.white : .blue)
            }
        }
    }

    @ViewBuilder
    private var badges: some View {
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
        if let channel = hit.channel {
            Text(channel.label).font(.system(size: 9)).foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
        }
    }

    private func load() async {
        let app = controller.app
        if clip == nil { loaded = try? await app.store.clips(for: [hit]).first }
        guard let clip, !Task.isCancelled else { return }
        switch hit.kind {
        case .image:
            if let data = try? await app.store.thumbnail(for: hit.id), !Task.isCancelled { icon = NSImage(data: data) }
        case .plainText:
            if case let .application(bundleID, _) = clip.source,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            }
        case .fileList: hasMissingFiles = await !app.files.missingFileIndices(in: clip.fileSnapshots).isEmpty
        case .richText: break
        }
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
