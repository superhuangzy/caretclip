import CaretClipCore
import SwiftUI

struct QuickPanelView: View {
    private struct ScrollTarget: Equatable {
        let id: UUID?
        let revision: Int
    }

    unowned let controller: QuickPanelController
    private var app: AppContainer { controller.app }
    private var panel: QuickPanelState { app.panel }
    @State private var source: ClipSource?

    var body: some View {
        VStack(spacing: 0) {
            search
            if panel.isVisible { captureBanner }
            filters
            history
            if let id = panel.pendingDeletion { confirmDeletion(id) }
            if panel.preferences.showsAccessBanner(app.access) { accessBanner }
            footer
        }
        .buttonStyle(.plain)
        .font(.system(size: 11))
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            if let source = panel.source {
                SourceChip(source: source) { controller.input.chooseSource(nil) }
            }
            PanelSearchField(input: controller.input, query: panel.searchQuery)
                .frame(height: 22)
            if panel.phase == .cycling {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
            } else if !panel.query.isEmpty {
                Button {
                    guard controller.input.acceptsActions else { return }
                    panel.query = ""
                    controller.input.focus()
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel(L10n.string("action.cancel"))
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 36)
    }

    private var filters: some View {
        HStack(spacing: 3) {
            ForEach(ClipFilter.allCases, id: \.self) { filter in
                let active = panel.filter == filter
                Button {
                    guard controller.input.acceptsActions else { return }
                    panel.filter = filter
                    controller.input.focus()
                } label: {
                    HStack(spacing: 3) {
                        if filter == .pinned { Image(systemName: "pin.fill").font(.system(size: 8)) }
                        Text(L10n.string("panel." + filter.rawValue))
                    }
                    .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                    .padding(.horizontal, 6)
                    .frame(height: 19)
                    .background(active ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                }
                .accessibilityAddTraits(active ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Text("\(panel.counts[panel.filter, default: 0])")
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).fixedSize()
            SourceFilterButton(controller: controller, name: panel.sourceName)
                .frame(width: 22, height: 19)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 9)
        .padding(.bottom, 5)
        .frame(height: 26)
        .overlay(alignment: .bottom) { Divider().opacity(0.55) }
    }

    @ViewBuilder
    private var history: some View {
        if panel.isRefreshing {
            Color.clear
        } else if panel.hits.isEmpty {
            let message = panel.emptyMessage
            PanelEmptyState(title: message.title, hint: message.hint)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(panel.hits) { hit in
                            VStack(spacing: 0) {
                                if panel.recentSectionID == hit.id {
                                    HStack {
                                        Rectangle().frame(height: 0.5)
                                        Text(L10n.string("panel.recent")).fixedSize()
                                        Rectangle().frame(height: 0.5)
                                    }
                                    .foregroundStyle(.tertiary)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .padding(.horizontal, 10)
                                    .frame(height: ClipMatch.sectionHeight)
                                }
                                QuickPanelRow(hit: hit, controller: controller)
                            }
                            .id(hit.id)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: ScrollTarget(id: panel.navigationTarget, revision: panel.navigationRevision)) { _, target in
                    guard let id = target.id else { return }
                    let anchor: UnitPoint? = id == panel.hits.first?.id ? .top : id == panel.hits.last?.id ? .bottom : nil
                    proxy.scrollTo(id, anchor: anchor)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("↵ " + L10n.string(panel.preferences.defaultPaste == .autoPaste ? "panel.paste" : "panel.copy"))
            Text("⇧↵ " + L10n.string("panel.plainText"))
            Text((panel.query.isEmpty ? "␣ " : "⌘Y ") + L10n.string("panel.preview"))
            Text("⌥P " + L10n.string("panel.pin"))
            Spacer(minLength: 0)
            if let source, panel.selectedID != nil, !panel.isRefreshing {
                let help = panel.source == nil ? L10n.string("panel.filterByApp", source.panelName) : L10n.string("panel.clearSource")
                Button {
                    controller.input.chooseSource(source, toggle: true)
                } label: {
                    PanelMatchText(source: source, query: panel.searchQuery).truncationMode(.middle)
                }
                .layoutPriority(-1)
                .accessibilityLabel(source.panelName)
                .help(help)
            }
        }
        .font(.system(size: 10))
        .lineLimit(1)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .overlay(alignment: .top) { Divider().opacity(0.55) }
        .task(id: panel.selectedID) {
            source = nil
            guard let id = panel.selectedID else { return }
            if let clip = controller.firstPage[id] {
                source = clip.source
            } else if let hit = panel.hits.first(where: { $0.id == id }),
                      let clip = try? await app.store.clips(for: [hit]).first, !Task.isCancelled
            {
                source = clip.source
            }
        }
    }

    @ViewBuilder
    private var captureBanner: some View {
        switch app.capture.state {
        case .active: EmptyView()
        case .accessDenied:
            banner(L10n.string("panel.accessDenied"), button: "panel.fix") {
                controller.dismiss()
                app.showGeneralSettings?()
            }
        case .paused(.ignoreNextCopy):
            banner(L10n.string("panel.ignoreNextCopy"), button: "action.cancel", action: resume)
        case .paused(.manual):
            banner(L10n.string("panel.paused"), button: "panel.resume", action: resume)
        case let .paused(.timed(until)):
            TimelineView(.periodic(from: app.clock.now, by: 60)) { context in
                let minutes = CapturePause.remainingMinutes(until: until, at: context.date)
                banner(L10n.string("panel.timed", minutes), button: "panel.resume", action: resume)
            }
        }
    }

    private func resume() {
        Task { await app.capture.resume() }
    }

    private func banner(_ title: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            Text(title)
            Spacer(minLength: 0)
            Button(L10n.string(button), action: action).foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.orange.opacity(0.10))
    }

    private func confirmDeletion(_ id: UUID) -> some View {
        HStack {
            Text(L10n.string("panel.deletePinned"))
            Spacer()
            Button(L10n.string("action.cancel")) {
                if panel.pendingDeletion == id { controller.input.send(.escape) }
            }
            Button(L10n.string("action.delete")) {
                if panel.pendingDeletion == id { controller.input.send(.enter) }
            }
            .foregroundStyle(.red)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.red.opacity(0.08))
    }

    private var accessBanner: some View {
        let restart = app.access == .pendingRestart
        return HStack(spacing: 6) {
            Text(L10n.string(restart ? "panel.pendingRestart" : "panel.notGranted"))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Button(L10n.string(restart ? "panel.restart" : "panel.enable")) {
                controller.dismiss()
                if restart {
                    Task {
                        do { try await app.restart() }
                        catch { app.showGeneralSettings?() }
                    }
                } else {
                    app.showGeneralSettings?()
                }
            }
            .foregroundStyle(Color.accentColor)
            .fixedSize()
            Button {
                app.preferences.dismissedAccessibilityBuild = AppIdentity.buildVersion
            } label: { Image(systemName: "xmark").frame(width: 14, height: 18) }
                .accessibilityLabel(L10n.string("action.close"))
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color.accentColor.opacity(0.08))
    }
}

struct PanelEmptyState: View {
    let title: String
    let hint: String?

    var body: some View {
        VStack(spacing: 6) {
            Text(title).lineLimit(2).truncationMode(.middle)
            if let hint {
                Text(hint).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension QuickPanelState {
    var sourceName: String? { source?.panelName ?? searchQuery.sourceValue?.clipDisplayText }

    var emptyMessage: (title: String, hint: String?) {
        let hint: String? = if !query.isEmpty { L10n.string("panel.clearSearchHint") }
        else if source != nil { L10n.string("panel.clearSourceHint") }
        else if filter == .all { L10n.string("panel.emptyHint") }
        else { nil }

        if searchFailed { return (L10n.string("storage.error"), query.isEmpty && source == nil ? nil : hint) }
        if let sourceName, sourceIsEmpty { return (L10n.string("panel.emptySource", sourceName), hint) }
        if sourceName != nil, counts[.all, default: 0] > 0 { return (L10n.string("panel.emptyFilters"), hint) }
        if isSearching { return (L10n.string("panel.noMatches", searchQuery.freeText.clipDisplayText), hint) }
        if filter == .all { return (L10n.string("panel.empty"), hint) }
        return (L10n.string(filter == .pinned ? "panel.emptyPinned" : "panel.emptyCategory"), hint)
    }
}

private struct SourceChip: View {
    let source: ClipSource
    let clear: () -> Void
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app") }
            }
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
            Text(source.panelName)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(source.panelName)
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill").frame(width: 16, height: 20).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.string("panel.clearSource"))
            .help(L10n.string("panel.clearSource"))
        }
        .font(.system(size: 11))
        .padding(.horizontal, 5)
        .frame(width: 104, height: 22)
        .background(Color.accentColor.opacity(0.15), in: Capsule())
        .task(id: source.bundleID) {
            icon = source.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
        }
    }
}

private struct SourceFilterButton: NSViewRepresentable {
    unowned let controller: QuickPanelController
    let name: String?

    func makeNSView(context _: Context) -> NSButton {
        let button = NSButton()
        button.target = controller
        button.action = #selector(QuickPanelController.showSourceMenu)
        button.refusesFirstResponder = true
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: nil)
        return button
    }

    func updateNSView(_ button: NSButton, context _: Context) {
        let label = name.map { L10n.string("panel.filteredBySource", $0) } ?? L10n.string("panel.filterBySource")
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.contentTintColor = name == nil ? .secondaryLabelColor : .controlAccentColor
    }
}
