import CaretClipCore
import SwiftUI

@MainActor @Observable
final class PreviewPanelController {
    let window = PanelWindow()
    private let state: QuickPanelState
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
        state = app.panel
        store = app.store
        files = app.files
        scheduler = app.scheduler
        window.becomesKeyOnlyIfNeeded = true
    }

    func show(_ id: UUID, frame: CGRect) {
        if window.frame != frame { window.setFrame(frame, display: true) }
        guard !isCurrent else { return }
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
                window.host(PreviewView(clip: clip, preview: state.preview, controller: self))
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
        clear()
    }

    private func clear() {
        load?.cancel()
        load = nil
        cancelProbe?()
        cancelProbe = nil
        documentRevision = nil
        missing = []
        scrollView = nil
        onShortcut = nil
        window.contentView = nil
    }
}

extension NSScrollView {
    func scrollPreview(up: Bool, page: Bool) {
        guard let documentView else { return }
        let bounds = contentView.bounds
        let step = page ? bounds.height * 0.85 : 96 / magnification
        let y = bounds.minY + (up ? -step : step)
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
    let preview: PanelPreviewState
    unowned let controller: PreviewPanelController
    @State private var formatted = true
    @State private var document = NSAttributedString()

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
                } else if let image = clip.clip.imageMetadata {
                    Text("\(image.width) × \(image.height)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            Divider()
            Group {
                if clip.clip.kind == .image {
                    if let image = preview.fullImage {
                        Image(decorative: image, scale: 1).resizable().scaledToFit().padding(10)
                    } else {
                        Text(L10n.string("panel.imageUnavailable"))
                    }
                } else {
                    let request = TextRequest(formatted: formatted, missing: controller.missing)
                    PreviewDocument(text: document, controller: controller)
                        .task(id: request) {
                            let text = await PreviewText.prepare(clip.payload, formatted: request.formatted, missing: request.missing)
                            if !Task.isCancelled { document = text }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text(clip.clip.source.panelName).lineLimit(1).truncationMode(.middle)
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

private struct PreviewDocument: NSViewRepresentable {
    let text: NSAttributedString
    unowned let controller: PreviewPanelController

    func makeNSView(context _: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = NSTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 8, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        controller.scrollView = scroll
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context _: Context) {
        guard let view = scroll.documentView as? NSTextView, view.attributedString() != text else { return }
        view.textStorage?.setAttributedString(text)
        view.scrollToBeginningOfDocument(nil)
    }
}
