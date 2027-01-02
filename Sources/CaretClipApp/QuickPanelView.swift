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
            PanelSearchField(input: controller.input, query: panel.query)
                .frame(height: 22)
            if panel.phase == .cycling {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
            } else if !panel.query.isEmpty {
                Button {
                    guard !controller.input.composition.hasMarkedText else { return }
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
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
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
            VStack(spacing: 6) {
                if panel.isSearching {
                    Text(L10n.string("panel.noMatches", panel.query.clipDisplayText))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(L10n.string("panel.clearSearchHint"))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if panel.filter == .all {
                    Text(L10n.string("panel.empty")).fontWeight(.medium)
                    Text(L10n.string("panel.emptyHint")).foregroundStyle(.secondary)
                } else {
                    Text(L10n.string(panel.filter == .pinned ? "panel.emptyPinned" : "panel.emptyCategory"))
                }
            }
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .padding(.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            Text("␣ " + L10n.string("panel.preview"))
            Text("⌥P " + L10n.string("panel.pin"))
            Spacer(minLength: 0)
            if let source {
                PanelMatchText(source: source, query: panel.searchQuery)
                    .truncationMode(.middle).foregroundStyle(.tertiary).layoutPriority(-1)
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
