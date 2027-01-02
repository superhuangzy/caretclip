import CaretClipCore
import SwiftUI

@MainActor @Observable
final class PreviewPanelController {
    let window = PanelWindow()
    private let input: QuickPanelInput
    private var state: QuickPanelState { input.panel }
    private let store: ClipStore
    private let files: any FileExistenceProbing
    private let scheduler: any CaretClipCore.Scheduler
    private var documentRevision: Int?
    var isCurrent: Bool { documentRevision == state.preview.documentRevision }
    private var load: Task<Void, Never>?
    private var cancelProbe: Cancellation?
    private(set) var missing: IndexSet = []
    // Same-Clip searches update the hosted view without replacing its document or selection.
    var query: SearchQuery { state.searchQuery }
    @ObservationIgnored weak var scrollView: NSScrollView?
    var textView: NSTextView? { scrollView?.documentView as? NSTextView }
    @ObservationIgnored var onShortcut: ((PreviewShortcut) -> Void)?

    init(app: AppContainer) {
        input = app.panelInput
        store = app.store
        files = app.files
        scheduler = app.scheduler
        window.becomesKeyOnlyIfNeeded = true
    }

    func show(_ id: UUID, frame: CGRect) {
        if window.frame != frame { window.setFrame(frame, display: true) }
        if isCurrent {
            (scrollView as? PreviewTextScrollView)?.find(query)
            return
        }
        clear()
        let revision = state.preview.documentRevision
        documentRevision = revision
        window.host(ProgressView().controlSize(.small))
        if !window.isVisible { window.orderFrontRegardless() }
        load = Task { [weak self, state, store] in
            do {
                guard state.preview.documentRevision == revision, state.selectedID == id,
                      let clip = try await state.loadPreview(in: store), !Task.isCancelled,
                      let self, isCurrent, documentRevision == revision else { return }
                if case let .fileList(snapshots) = clip.payload { observe(snapshots, revision: revision) }
                let document: NSScrollView?
                if clip.clip.kind == .image {
                    document = state.preview.decodedImage.map { image in
                        let scroll = PreviewImageScrollView(frame: .zero)
                        scroll.display(image, input: input)
                        onShortcut = { [weak scroll] in scroll?.zoom($0) }
                        return scroll
                    }
                } else {
                    let text = PreviewTextScrollView(frame: .zero)
                    document = text
                    onShortcut = { [weak text] in text?.jump($0) }
                }
                scrollView = document
                window.host(PreviewView(clip: clip, controller: self, scroll: document))
            } catch {
                guard !Task.isCancelled, let self, isCurrent, documentRevision == revision else { return }
                DiagnosticCategory.panel.log.error("Preview unavailable")
                window.host(Text(L10n.string("panel.unavailable")).foregroundStyle(.secondary))
            }
        }
    }

    private func observe(_ snapshots: [FileSnapshot], revision: Int) {
        cancelProbe = scheduler.schedule(after: 0, repeating: 1, tolerance: 0.1) { [weak self, files] in
            let indices = await files.missingFileIndices(in: snapshots)
            guard let self, isCurrent, documentRevision == revision, indices != missing else { return }
            missing = indices
        }
    }

    func hide() {
        guard documentRevision != nil else { return }
        window.orderOut(nil)
        if isCurrent { state.preview.dismiss() }
        clear()
    }

    private func clear() {
        load?.cancel()
        load = nil
        cancelProbe?()
        cancelProbe = nil
        documentRevision = nil
        missing = []
        (scrollView as? PreviewTextScrollView)?.cancelFind()
        let image = scrollView as? PreviewImageScrollView
        image?.clear()
        scrollView = nil
        onShortcut = nil
        window.contentView = nil
        if image != nil { CATransaction.flush() }
    }
}

extension NSScrollView {
    func scrollPreview(up: Bool, page: Bool) {
        guard let documentView else { return }
        let bounds = contentView.bounds
        let step = page ? bounds.height * 0.85 : 96 / magnification
        let y = bounds.minY + (up ? -step : step)
        if let image = self as? PreviewImageScrollView { return image.pan(to: CGPoint(x: bounds.minX, y: y)) }
        contentView.scroll(to: CGPoint(x: bounds.minX, y: max(0, min(y, documentView.bounds.height - bounds.height))))
        reflectScrolledClipView(contentView)
    }
}

extension ClipSource {
    var panelName: String {
        switch self {
        case let .application(_, name): name.clipDisplayText
        case .unknown: L10n.string("panel.unknownSource")
        }
    }
}

private struct PreviewView: View {
    private struct TextRequest: Equatable {
        let formatted: Bool
        let missing: IndexSet
    }

    let clip: CapturedClip
    unowned let controller: PreviewPanelController
    let scroll: NSScrollView?
    @State private var formatted = true

    private var kind: String {
        switch clip.clip.kind {
        case .plainText: L10n.string("panel.plainText")
        case .richText: L10n.string("panel.richText")
        case .fileList: L10n.string("panel.files")
        case .image: L10n.string("panel.images")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(kind).fontWeight(.semibold)
                Spacer()
                if clip.clip.kind == .richText {
                    Picker("", selection: $formatted) {
                        Text(L10n.string("panel.richText")).tag(true)
                        Text(L10n.string("panel.plainText")).tag(false)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize()
                } else if let image = scroll as? PreviewImageScrollView {
                    ImageZoomControls(scroll: image)
                }
                if let text = scroll as? PreviewTextScrollView, let count = text.matchCount {
                    Text(count).monospacedDigit().accessibilityLabel(text.matchDescription)
                    Button { text.jump(.previousMatch) } label: {
                        Image(systemName: "chevron.up")
                    }
                    .accessibilityLabel(L10n.string("panel.previousMatch"))
                    .help(L10n.string("panel.previousMatch") + " ⇧⌘G")
                    Button { text.jump(.nextMatch) } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel(L10n.string("panel.nextMatch"))
                    .help(L10n.string("panel.nextMatch") + " ⌘G")
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .frame(height: 32)
            Divider()
            Group {
                if let text = scroll as? PreviewTextScrollView {
                    let request = TextRequest(formatted: formatted, missing: controller.missing)
                    PreviewDocument(scroll: text)
                        .task(id: request) {
                            let document = await PreviewText.prepare(clip.payload, formatted: request.formatted, missing: request.missing)
                            guard !Task.isCancelled, controller.isCurrent, controller.scrollView === text else { return }
                            text.display(document, query: controller.query)
                        }
                } else if let scroll {
                    PreviewDocument(scroll: scroll)
                } else {
                    Text(L10n.string("panel.imageUnavailable"))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                PanelMatchText(source: clip.clip.source, query: controller.query).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: clip.clip.totalPayloadBytes, countStyle: .file))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
        }
        .font(.system(size: 11))
    }
}

private struct ImageZoomControls: View {
    let scroll: PreviewImageScrollView

    var body: some View {
        if let size = scroll.originalPixelSize {
            Text(verbatim: "\(Int(size.width)) × \(Int(size.height))").monospacedDigit().foregroundStyle(.secondary)
        }
        Button { scroll.zoom(.zoomOut) } label: { Image(systemName: "minus") }
            .disabled(!scroll.canZoomOut)
            .accessibilityLabel(L10n.string("panel.zoomOut"))
            .help(L10n.string("panel.zoomOut") + " ⌘-")
        Button { scroll.zoom(.resetZoom) } label: {
            Text(verbatim: "\(scroll.zoomPercent)%").monospacedDigit().frame(minWidth: 34)
        }
        .accessibilityLabel(scroll.zoomDescription)
        .help(scroll.zoomDescription + " ⌘0 · " + L10n.string("panel.zoomHelp"))
        Button { scroll.zoom(.zoomIn) } label: { Image(systemName: "plus") }
            .disabled(!scroll.canZoomIn)
            .accessibilityLabel(L10n.string("panel.zoomIn"))
            .help(L10n.string("panel.zoomIn") + " ⌘=")
    }
}

private struct PreviewDocument: NSViewRepresentable {
    let scroll: NSScrollView

    func makeNSView(context _: Context) -> NSScrollView { scroll }

    func updateNSView(_: NSScrollView, context _: Context) {}
}
