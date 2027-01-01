import CaretClipCore
import SwiftUI

extension QuickPanelState {
    var recentSectionID: UUID? { !isSearching && hits.first?.isPinned == true ? slots.first : nil }

    func panelSize(capture: CaptureState, access: AccessibilityAccessState) -> CGSize {
        let section: CGFloat = recentSectionID == nil ? 0 : 20
        let list = min(316, max(110, CGFloat(hits.count) * 28 + section + 8))
        let bannerCount = [capture != .active, preferences.showsAccessBanner(access), pendingDeletion != nil].filter(\.self).count
        return CGSize(width: 340, height: 62 + list + 26 + CGFloat(bannerCount) * 28)
    }
}

extension PanelPlacement {
    var sidePreviewFrame: CGRect {
        previewFrame(size: CGSize(width: 348, height: min(410, max(280, frame.height))))
    }
}

final class PanelWindow: NSPanel {
    var onResign: (() -> Void)?

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 340, height: 380),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .stationary, .ignoresCycle, .canJoinAllApplications]
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResign?()
    }

    func host(_ view: some View) {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let host = FirstMouseHostingView(rootView: view
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PanelMaterial())
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.75).allowsHitTesting(false)))
        host.sizingOptions = []
        contentView = host
    }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

private struct PanelMaterial: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_: NSVisualEffectView, context _: Context) {}
}

extension PasteOutcome {
    var panelMessage: String? {
        switch self {
        case .allFilesMissing: return L10n.string("panel.missingFiles")
        case .clipboardChanged: return L10n.string("panel.clipboardChanged")
        case .busy: return nil
        case let .copied(skipped, hint):
            let files = skipped > 0 ? L10n.string("panel.skippedFiles", skipped) : nil
            guard hint else { return files }
            return [files, L10n.string("panel.copied")].compactMap(\.self).joined(separator: "\n")
        case let .pasted(skipped): return skipped > 0 ? L10n.string("panel.skippedFiles", skipped) : nil
        }
    }
}

@MainActor
final class PanelHUD {
    private let window = PanelWindow()
    private var cancelTimer: Cancellation?

    func show(_ message: String, over frame: CGRect, scheduler: any CaretClipCore.Scheduler) {
        cancelTimer?()
        window.ignoresMouseEvents = true
        window.host(Text(message).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center).padding(.horizontal, 12))
        window.setFrame(CGRect(x: frame.minX + 8, y: frame.midY - 28, width: frame.width - 16, height: 56), display: true)
        window.orderFrontRegardless()
        cancelTimer = scheduler.schedule(after: 2, repeating: nil, tolerance: 0.1) { [weak self] in self?.hide() }
    }

    func hide() {
        cancelTimer?()
        cancelTimer = nil
        window.orderOut(nil)
    }
}
