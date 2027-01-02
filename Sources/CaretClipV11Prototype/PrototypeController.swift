import AppKit
import Carbon
import CaretClipCore
import SwiftUI

// MARK: - Nonactivating Panel Window (exact mirror of production PanelWindow.swift)

final class PrototypePanelWindow: NSPanel {
    var onResign: (() -> Void)?

    init(becomesKeyOnlyIfNeeded: Bool = false) {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 340, height: 380),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isFloatingPanel = true
        self.becomesKeyOnlyIfNeeded = becomesKeyOnlyIfNeeded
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

    func hostPanel(_ view: some View) {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let host = PrototypeFirstMouseHostingView(
            rootView: view
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PrototypePanelMaterial())
                .clipShape(shape)
                .overlay(shape.strokeBorder(.primary.opacity(0.14), lineWidth: 0.75).allowsHitTesting(false))
        )
        host.sizingOptions = []
        contentView = host
    }

    func hostDeck(_ view: some View) {
        let host = PrototypeFirstMouseHostingView(rootView: view)
        host.sizingOptions = []
        contentView = host
    }
}

private final class PrototypeFirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

private struct PrototypePanelMaterial: NSViewRepresentable {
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

private final class PrototypeSearchField: NSTextField {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

// MARK: - Prototype Scenario Presets

enum PrototypePreset {
    case thumbnailOverview
    case imagesFilter
    case longScreenshot
    case mobilePortrait
    case transparentPNG
    case pinyinZSYH
    case deepDocCentering
    case richTextPreview
    case thousandStress
    case sourceFilterDemo
    case unicodeAndPath
}

// MARK: - Main Prototype Controller

@MainActor
final class PrototypeController: NSObject, NSTextFieldDelegate {
    let store: PrototypeStore
    let mainWindow = PrototypePanelWindow(becomesKeyOnlyIfNeeded: false)
    let previewWindow = PrototypePanelWindow(becomesKeyOnlyIfNeeded: true)
    let deckWindow = PrototypePanelWindow(becomesKeyOnlyIfNeeded: true)

    weak var searchField: NSTextField?
    weak var previewTextView: NSTextView?
    weak var previewImageScrollView: PrototypeZoomScrollView?

    private var statusItem: NSStatusItem?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var monitors: [Any] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var telemetryTimer: Timer?
    private var hoverTimer: Timer?
    private var spaceHoldTimer: Timer?
    private var spaceHeldSince: Date?
    private var lastPointer: CGPoint?
    private var lastMotionTime: Date?
    private var placement: PanelPlacement?
    private var panelVisible = true

    var searchEditor: NSTextView? { searchField?.currentEditor() as? NSTextView }

    override init() {
        store = PrototypeStore(clips: PrototypeFixtures.buildAll())
        super.init()
        setupWindows()
        setupStatusBar()
        installHotKey()
        installMonitors()
        startTelemetryTimer()
        synchronizeLayoutAndPreview()
    }

    private func setupWindows() {
        mainWindow.hostPanel(PrototypeQuickPanelView(controller: self))
        previewWindow.hostPanel(PrototypePreviewView(controller: self))
        deckWindow.isMovableByWindowBackground = true
        deckWindow.hostDeck(PrototypeDeckView(controller: self))

        mainWindow.onResign = { [weak self] in self?.handleResignKey() }
        previewWindow.onResign = { [weak self] in self?.handleResignKey() }

        positionPanelsCentered()
        showPanels(captureHost: true)
    }

    private func positionPanelsCentered() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = store.panelSize()
        // Anchor top edge cleanly so dynamic height changes (Variant A/B/C/D) grow downward like real caret placement
        let topAnchorY = min(visible.maxY - 96, visible.midY + 230)
        let caretRect = CGRect(x: visible.midX - 348, y: topAnchorY + 6, width: 1, height: 18)
        let panelScreen = PanelScreen(frame: screen.frame, visibleFrame: visible)
        let p = PanelPlacement(anchor: .caret(caretRect), screen: panelScreen, size: size)
        placement = p
        mainWindow.setFrame(p.frame, display: true)

        let deckWidth: CGFloat = 950
        let deckHeight: CGFloat = 156
        let deckFrame = CGRect(
            x: visible.midX - deckWidth / 2,
            y: max(visible.minY + 18, topAnchorY - 418 - deckHeight - 16),
            width: min(deckWidth, visible.width - 24),
            height: deckHeight
        )
        deckWindow.setFrame(deckFrame, display: true)
    }

    func showPanels(captureHost: Bool) {
        if captureHost { captureFrontmostHost() }
        panelVisible = true
        let size = store.panelSize()
        if var p = placement {
            p.resize(height: size.height)
            placement = p
            mainWindow.setFrame(p.frame, display: true)
        }
        mainWindow.orderFrontRegardless()
        mainWindow.makeKey()
        deckWindow.orderFrontRegardless()
        focusSearchField()
        synchronizeLayoutAndPreview()
        store.telemetry.log("唤起非激活 Quick Panel (NSApp.isActive=\(NSApp.isActive))")
    }

    func dismissPanels() {
        panelVisible = false
        hoverTimer?.invalidate()
        spaceHoldTimer?.invalidate()
        store.dismissPreview(reason: "关闭面板")
        store.query = ""
        store.sourceCapsule = nil
        store.filter = .all
        store.pendingDeletionID = nil
        store.recompute()
        previewWindow.orderOut(nil)
        mainWindow.orderOut(nil)
        store.telemetry.log("收起 Quick Panel (按 ⌥⇧P 或点击菜单栏 🧪 重新唤起)")
    }

    private func captureFrontmostHost() {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           let bundleID = front.bundleIdentifier
        {
            let name = front.localizedName ?? bundleID
            store.realFrontmostHost = .application(bundleID: bundleID, displayName: name)
            store.telemetry.frontmostHostName = name
            store.telemetry.frontmostHostBundleID = bundleID
        } else {
            store.realFrontmostHost = nil
            store.telemetry.frontmostHostName = "未知/自身"
            store.telemetry.frontmostHostBundleID = nil
        }
    }

    func toggleEphemeralMode() {
        store.ephemeralMode.toggle()
        if store.ephemeralMode {
            store.telemetry.log("进入「真实失焦态」：点击外部/切换应用会自动关闭，按 ⌥⇧P 在任意宿主上方唤起！")
        } else {
            store.telemetry.log("返回「常驻对比态」：点击外部不关闭面板，方便连续切换方案对比")
            if !panelVisible { showPanels(captureHost: false) }
        }
    }

    func applyAppearance() {
        let app = store.appearanceMode.nsAppearance
        mainWindow.appearance = app
        previewWindow.appearance = app
    }

    func synchronizeLayoutAndPreview() {
        guard panelVisible else { return }
        withObservationTracking {
            _ = store.hits
            _ = store.selectedID
            _ = store.thumbnailVariant
            _ = store.filter
            _ = store.pendingDeletionID
            _ = store.previewMode
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.synchronizeLayoutAndPreview()
            }
        }

        let size = store.panelSize()
        if var p = placement {
            p.resize(height: size.height)
            placement = p
            if mainWindow.frame != p.frame {
                mainWindow.setFrame(p.frame, display: true)
            }
            if store.previewMode != .hidden, store.selectedID != nil {
                let previewFrame = p.previewFrame(size: CGSize(width: 348, height: min(410, max(280, p.frame.height))))
                if previewWindow.frame != previewFrame {
                    previewWindow.setFrame(previewFrame, display: true)
                }
                if !previewWindow.isVisible {
                    previewWindow.orderFrontRegardless()
                }
            } else if previewWindow.isVisible {
                let returnFocus = previewWindow.isKeyWindow
                previewWindow.orderOut(nil)
                if returnFocus {
                    mainWindow.makeKey()
                    focusSearchField()
                }
            }
        }
        store.updatePanelMetrics()
    }

    // MARK: - Search Field & IME Guard

    func makeSearchField() -> NSTextField {
        let field = PrototypeSearchField(frame: .zero)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13.5)
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.placeholderString = "搜索剪贴板历史，或输入 app:来源…"
        field.delegate = self
        searchField = field
        return field
    }

    func focusSearchField() {
        mainWindow.makeFirstResponder(searchField)
        if let editor = searchEditor {
            editor.isAutomaticTextCompletionEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
        }
    }

    var hasIMEComposition: Bool {
        let picker = NSApp.windows.contains { $0.isVisible && $0.className.contains("CharacterPicker") }
        return searchEditor?.hasMarkedText() == true || picker
    }

    func controlTextDidChange(_: Notification) {
        guard let field = searchField, searchEditor?.hasMarkedText() != true else { return }
        if store.query != field.stringValue {
            store.query = field.stringValue
            store.recompute()
        }
    }

    func control(_: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            handleEscape()
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(by: -1)
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(by: 1)
            return true
        case #selector(NSResponder.insertTab(_:)):
            cycleFilter(delta: 1)
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            cycleFilter(delta: -1)
            return true
        case #selector(NSResponder.deleteBackward(_:)):
            // Rule from #38: Backspace on completely empty text removes source capsule in 1 press!
            if store.query.isEmpty, textView.selectedRange().location == 0, textView.selectedRange().length == 0, store.sourceCapsule != nil {
                store.setSourceCapsuleFromUI(nil)
                store.telemetry.log("空框按 ⌫ 移除来源胶囊")
                return true
            }
            return false
        case #selector(NSResponder.insertNewline(_:)):
            if store.pendingDeletionID != nil {
                store.confirmPendingDeletion()
                return true
            }
            if let id = store.selectedID, let clip = store.clip(for: id) {
                store.telemetry.log("↵ 模拟粘贴：\(clip.displaySummary.prefix(24))")
            }
            return true
        default:
            return false
        }
    }

    // MARK: - 6-Layer Escape Sequence (#38)

    private func handleEscape() {
        if hasIMEComposition {
            store.telemetry.lastEscLayer = "L1: IME 组合态交还系统"
            return
        }
        if store.pendingDeletionID != nil {
            store.pendingDeletionID = nil
            store.updatePanelMetrics()
            store.telemetry.lastEscLayer = "L2: 取消置顶删除确认"
            store.telemetry.log("Esc L2 → 取消置顶删除确认条")
            return
        }
        if store.previewMode != .hidden {
            store.dismissPreview(reason: "Esc L3")
            store.telemetry.lastEscLayer = "L3: 关闭侧边预览窗"
            return
        }
        if !store.query.isEmpty {
            store.query = ""
            store.recompute()
            store.telemetry.lastEscLayer = "L4: 清空搜索词 (保胶囊)"
            store.telemetry.log("Esc L4 → 清空搜索文本，保留左侧来源胶囊")
            return
        }
        if store.sourceCapsule != nil {
            store.setSourceCapsuleFromUI(nil)
            store.telemetry.lastEscLayer = "L5: 清除来源胶囊"
            store.telemetry.log("Esc L5 → 清除来源胶囊")
            return
        }
        store.telemetry.lastEscLayer = "L6: 关闭 Quick Panel"
        if store.ephemeralMode {
            dismissPanels()
        } else {
            store.telemetry.log("Esc L6 → 真实态下将关闭面板（当前为常驻对比态）")
        }
    }

    // MARK: - Navigation, Hover Aiming & Preview Interaction Lock (#40)

    func moveSelection(by delta: Int) {
        hoverTimer?.invalidate()
        store.isKeyboardNavigating = true
        lastPointer = NSEvent.mouseLocation
        guard !store.hits.isEmpty else { return }
        let idx = store.hits.firstIndex { $0.id == store.selectedID } ?? 0
        let next = (idx + delta + store.hits.count) % store.hits.count
        store.selectedID = store.hits[next].id
        store.navigationRevision &+= 1
        store.previewActiveMatchIndex = 0
        store.updatePanelMetrics()
    }

    func cycleFilter(delta: Int) {
        let all = ClipFilter.allCases
        let idx = all.firstIndex(of: store.filter) ?? 0
        store.filter = all[(idx + delta + all.count) % all.count]
        store.recompute()
    }

    func clickRow(_ id: UUID) {
        store.selectedID = id
        if let clip = store.clip(for: id) {
            store.telemetry.log("点击行：\(clip.displaySummary.prefix(26))")
        }
        store.updatePanelMetrics()
    }

    func setPreviewInteracting(_ active: Bool) {
        store.previewIsInteracting = active
        store.telemetry.isInteracting = active
        if !active {
            // Sync lastPointer on release so sweeping across rows won't accidentally switch selection!
            lastPointer = NSEvent.mouseLocation
        }
    }

    func hoverRow(_ id: UUID, at point: CGPoint) {
        // Strict #40 guard: never switch selectedID while user is dragging/pinching preview image!
        guard !store.previewIsInteracting, store.pendingDeletionID == nil else { return }
        if store.isKeyboardNavigating, lastPointer == point { return }
        let previous = lastPointer
        lastPointer = point
        store.isKeyboardNavigating = false

        if isAimingTowardPreview(from: previous, through: point) {
            return
        }
        if store.selectedID != id {
            store.selectedID = id
            store.previewActiveMatchIndex = 0
            store.updatePanelMetrics()
        }
        if store.previewMode == .hidden {
            hoverTimer?.invalidate()
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.34, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.panelVisible, self.store.previewMode == .hidden else { return }
                    self.store.setPreviewMode(.hover, reason: "悬停 340ms")
                }
            }
        }
    }

    func leaveRow(_ id: UUID) {
        if store.selectedID == id {
            hoverTimer?.invalidate()
        }
    }

    private func isAimingTowardPreview(from previous: CGPoint?, through point: CGPoint) -> Bool {
        let now = Date()
        defer { lastMotionTime = now }
        guard store.previewMode != .hidden, previewWindow.isVisible,
              let previous, let lastMotionTime, now.timeIntervalSince(lastMotionTime) < 0.28 else { return false }
        let frame = previewWindow.frame
        let edge = previous.x < frame.minX ? frame.minX : frame.maxX
        guard edge != previous.x else { return false }
        let fraction = (point.x - previous.x) / (edge - previous.x)
        guard fraction > 0, fraction <= 1 else { return false }
        let y = previous.y + (point.y - previous.y) / fraction
        return y >= frame.minY - 20 && y <= frame.maxY + 20
    }

    // MARK: - Preview Commands (Zoom, Scroll, ⌘G/⇧⌘G, Magnify Telemetry)

    func sendImageZoom(_ cmd: ImageZoomCommand) {
        store.previewZoomCommand = cmd
        store.previewZoomCommandToken &+= 1
    }

    func sendPreviewScroll(_ cmd: PreviewScrollCommand) {
        store.previewScrollCommand = cmd
        store.previewScrollCommandToken &+= 1
    }

    func jumpPreviewMatch(forward: Bool) {
        let count = store.previewTotalMatches
        guard count > 0 else { return }
        store.previewActiveMatchIndex = (store.previewActiveMatchIndex + (forward ? 1 : -1) + count) % count
        store.previewFindJumpToken &+= 1
        store.telemetry.log(forward ? "⌘G 下一处命中 (\(store.previewActiveMatchIndex + 1)/\(count))" : "⇧⌘G 上一处命中 (\(store.previewActiveMatchIndex + 1)/\(count))")
    }

    func recordMagnifyRoute(_ route: String, isSmart: Bool) {
        store.telemetry.lastMagnifyRoute = route
        if isSmart {
            store.telemetry.smartMagnifyCount += 1
        } else if route.contains("直达") {
            store.telemetry.magnifyEventsDirect += 1
        } else {
            store.telemetry.magnifyEventsForwarded += 1
        }
        store.telemetry.log("触控板\(isSmart ? "智能双击" : "捏合") → \(route) (NSApp.isActive=\(NSApp.isActive))")
    }

    // MARK: - Event Monitors (Keyboard, Magnify Probe, Ephemeral Focus)

    private func installMonitors() {
        let localMask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .leftMouseDown, .magnify, .smartMagnify]
        if let local = NSEvent.addLocalMonitorForEvents(matching: localMask, handler: { [weak self] event in
            guard let self else { return event }
            return handleLocalEvent(event)
        }) { monitors.append(local) }

        // Read-only Global diagnostic probe for .magnify / .smartMagnify when NSApp.isActive == false!
        if let globalMag = NSEvent.addGlobalMonitorForEvents(matching: [.magnify, .smartMagnify], handler: { [weak self] event in
            guard let self, self.panelVisible, self.previewWindow.isVisible else { return }
            let pt = NSEvent.mouseLocation
            guard self.previewWindow.frame.contains(pt) else { return }
            self.store.telemetry.magnifyEventsGlobalOnly += 1
            self.store.telemetry.lastMagnifyRoute = "⚠️ 仅 Global (WindowServer 投给了宿主!)"
            self.store.telemetry.log("⚠️ GlobalOnly .\(event.type == .smartMagnify ? "smartMagnify" : "magnify")：系统在非激活态将捏合投递给了宿主应用！")
        }) { monitors.append(globalMag) }

        // Outside click monitor for Ephemeral Mode
        if let globalClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            guard let self, self.panelVisible, self.store.ephemeralMode, !self.hasIMEComposition else { return }
            let pt = NSEvent.mouseLocation
            if self.mainWindow.frame.contains(pt) || (self.previewWindow.isVisible && self.previewWindow.frame.contains(pt)) || self.deckWindow.frame.contains(pt) {
                return
            }
            self.dismissPanels()
        }) { monitors.append(globalClick) }

        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier ?? 0
            let name = app?.localizedName ?? "未知"
            let bid = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                if pid != ProcessInfo.processInfo.processIdentifier {
                    self.store.telemetry.frontmostHostName = name
                    self.store.telemetry.frontmostHostBundleID = bid
                    if let bid { self.store.realFrontmostHost = .application(bundleID: bid, displayName: name) }
                    if self.store.ephemeralMode, self.panelVisible {
                        self.dismissPanels()
                    }
                }
            }
        })
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        // 1. Trackpad .magnify / .smartMagnify routing diagnostic & optional forwarding
        if event.type == .magnify || event.type == .smartMagnify {
            if panelVisible, previewWindow.isVisible,
               previewWindow.frame.contains(NSEvent.mouseLocation),
               let imgScroll = previewImageScrollView
            {
                // Check if event's own window is NOT previewWindow (meaning WindowServer routed it to key mainWindow instead!)
                if event.window !== previewWindow, store.forwardMagnifyViaLocalMonitor {
                    if event.type == .smartMagnify {
                        imgScroll.handleForwardedSmartMagnify(event)
                    } else {
                        imgScroll.handleForwardedMagnify(event)
                    }
                    return nil
                }
            }
            return event
        }

        guard panelVisible else { return event }
        let target = event.window ?? NSApp.keyWindow
        let isInternal = target === mainWindow || target === previewWindow

        if event.type == .keyUp {
            if Int(event.keyCode) == kVK_Space, spaceHeldSince != nil {
                handleSpaceUp()
                return nil
            }
            return event
        }

        guard event.type == .keyDown, isInternal else { return event }

        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Respect IME composition!
        if hasIMEComposition {
            if code == kVK_Escape {
                store.telemetry.lastEscLayer = "L1: IME 组合态交还系统"
            }
            return event
        }

        // Fixed ⌘Y: universal preview toggle in ANY search state (#39)
        if flags == .command, code == kVK_ANSI_Y {
            if store.previewMode != .hidden {
                store.dismissPreview(reason: "⌘Y 切换关闭")
            } else if store.selectedID != nil {
                store.setPreviewMode(.locked, reason: "⌘Y 搜索/常态唤起")
            }
            return nil
        }

        // ⌘G / ⇧⌘G: next / previous match in preview (#39)
        if (flags == .command || flags == [.command, .shift]), code == kVK_ANSI_G {
            if store.previewMode != .hidden, store.previewTotalMatches > 0 {
                jumpPreviewMatch(forward: !flags.contains(.shift))
            }
            return nil // Silent consume without system beep (#39)
        }

        // Image Zoom shortcuts: ⌘= / ⇧⌘= / ⌘- / ⌘0 (#40)
        if flags == .command || flags == [.command, .shift] {
            if code == kVK_ANSI_Equal || code == kVK_ANSI_KeypadPlus {
                if isShowingImagePreview { sendImageZoom(.zoomIn) }
                return nil
            }
            if flags == .command, code == kVK_ANSI_Minus || code == kVK_ANSI_KeypadMinus {
                if isShowingImagePreview { sendImageZoom(.zoomOut) }
                return nil
            }
            if flags == .command, code == kVK_ANSI_0 || code == kVK_ANSI_Keypad0 {
                if isShowingImagePreview { sendImageZoom(.toggleDefaultAnd100) }
                return nil
            }
        }

        // ⌥A: In-panel toggle current frontmost host Source Filter (#38)
        if flags == .option, code == kVK_ANSI_A {
            store.toggleCurrentHostFilter()
            return nil
        }

        // ⌥P: toggle pin; ⌥⌫: delete / confirm pinned deletion
        if flags == .option, code == kVK_ANSI_P, let id = store.selectedID {
            store.togglePin(id)
            return nil
        }
        if flags == .option, code == kVK_Delete, let id = store.selectedID {
            store.requestDelete(id)
            return nil
        }

        // ⌥↑/⌥↓ (96pt) & PageUp/PageDown (85% viewport) for BOTH Text & Image Preview (#40)
        // Note: ⌥←/⌥→ intentionally untouched so search field word cursor works!
        if flags == .option, (code == kVK_UpArrow || code == kVK_DownArrow) {
            if store.previewMode != .hidden {
                sendPreviewScroll(code == kVK_UpArrow ? .lineUp : .lineDown)
                return nil
            }
        }
        if flags.isEmpty, (code == kVK_PageUp || code == kVK_PageDown) {
            if store.previewMode != .hidden {
                sendPreviewScroll(code == kVK_PageUp ? .pageUp : .pageDown)
                return nil
            }
        }

        // Space short-press lock / long-press peek when search text is EMPTY (works even with Source Capsule!)
        if flags.isEmpty, code == kVK_Space, store.query.isEmpty, store.selectedID != nil {
            if !event.isARepeat {
                handleSpaceDown()
            }
            return nil
        }

        // Escape when focus is on preview window (when mainWindow field editor isn't active)
        if code == kVK_Escape, target === previewWindow {
            handleEscape()
            return nil
        }

        // Ctrl+Opt+Left/Right: cycle thumbnail variant cleanly without stealing search arrows
        if flags == [.control, .option], code == kVK_LeftArrow {
            store.thumbnailVariant = store.thumbnailVariant.previous()
            store.updatePanelMetrics()
            return nil
        }
        if flags == [.control, .option], code == kVK_RightArrow {
            store.thumbnailVariant = store.thumbnailVariant.next()
            store.updatePanelMetrics()
            return nil
        }

        return event
    }

    private var isShowingImagePreview: Bool {
        guard store.previewMode != .hidden, let id = store.selectedID else { return false }
        return store.clip(for: id)?.kind == .image
    }

    private func handleSpaceDown() {
        spaceHeldSince = Date()
        spaceHoldTimer?.invalidate()
        spaceHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.26, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.spaceHeldSince != nil else { return }
                self.store.setPreviewMode(.peeking, reason: "长按 Space 窥视")
            }
        }
    }

    private func handleSpaceUp() {
        guard let held = spaceHeldSince else { return }
        spaceHeldSince = nil
        spaceHoldTimer?.invalidate()
        if store.previewMode == .hidden, Date().timeIntervalSince(held) < 0.26 {
            store.setPreviewMode(.locked, reason: "短按 Space 锁定")
        } else {
            store.dismissPreview(reason: "松开/再按 Space 关闭")
        }
    }

    private func handleResignKey() {
        guard store.ephemeralMode, panelVisible else { return }
        Task { @MainActor [weak self] in
            guard let self, self.store.ephemeralMode, self.panelVisible,
                  !self.mainWindow.isKeyWindow, !self.previewWindow.isKeyWindow, !self.hasIMEComposition else { return }
            self.dismissPanels()
        }
    }

    // MARK: - Quick Scenario Presets

    func applyPreset(_ preset: PrototypePreset) {
        if !panelVisible { showPanels(captureHost: false) }
        store.pendingDeletionID = nil
        switch preset {
        case .thumbnailOverview:
            store.query = ""
            store.sourceCapsule = nil
            store.filter = .all
            store.recompute()
            store.dismissPreview()
            store.selectedID = store.hits.first { $0.kind == .image }?.id ?? store.hits.first?.id
        case .imagesFilter:
            store.query = ""
            store.sourceCapsule = nil
            store.filter = .images
            store.recompute()
            store.dismissPreview()
            store.selectedID = store.hits.first?.id
        case .longScreenshot:
            store.query = ""
            store.sourceCapsule = nil
            store.filter = .images
            store.recompute()
            if let longClip = store.clips.first(where: { $0.imageMetadata?.height == 12000 }) {
                store.selectedID = longClip.id
                store.setPreviewMode(.locked, reason: "场景：1200×12000 长图实测")
            }
        case .mobilePortrait:
            store.query = ""
            store.sourceCapsule = nil
            store.filter = .images
            store.recompute()
            if let mobile = store.clips.first(where: { $0.imageMetadata?.height == 2532 }) {
                store.selectedID = mobile.id
                store.setPreviewMode(.locked, reason: "场景：9:16 手机竖图实测")
            }
        case .transparentPNG:
            store.query = ""
            store.sourceCapsule = nil
            store.filter = .images
            store.recompute()
            if let alpha = store.clips.first(where: { $0.imageMetadata?.width == 1024 && $0.hasAlpha }) {
                store.selectedID = alpha.id
                store.setPreviewMode(.locked, reason: "场景：1024×1024 透明PNG")
            }
        case .pinyinZSYH:
            store.sourceCapsule = nil
            store.filter = .all
            store.query = "zsyh"
            store.recompute()
            store.dismissPreview()
        case .deepDocCentering:
            store.sourceCapsule = nil
            store.filter = .all
            store.query = "renderingAttributesValidator"
            store.recompute()
            store.setPreviewMode(.locked, reason: "场景：深层长文定位 + ⌘G")
        case .richTextPreview:
            store.sourceCapsule = nil
            store.filter = .all
            store.query = "CaretClip"
            store.recompute()
            if let rtf = store.clips.first(where: { $0.kind == .richText }) {
                store.selectedID = rtf.id
                store.setPreviewMode(.locked, reason: "场景：富文本 RTF 双态高亮")
            }
        case .thousandStress:
            store.sourceCapsule = nil
            store.filter = .all
            store.query = "token"
            store.recompute()
            store.setPreviewMode(.locked, reason: "场景：1000+ 命中上限压测")
        case .sourceFilterDemo:
            store.filter = .all
            store.query = ""
            store.setSourceCapsuleFromUI(.application(bundleID: "com.microsoft.VSCode", displayName: "Visual Studio Code"))
            store.dismissPreview()
        case .unicodeAndPath:
            store.sourceCapsule = nil
            store.filter = .all
            store.query = "安全截断"
            store.recompute()
            store.dismissPreview()
        }
        focusSearchField()
        store.updatePanelMetrics()
    }

    // MARK: - Menu Bar & Global Carbon HotKey (⌥⇧P)

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "🧪 v1.1原型"
        let menu = NSMenu()
        let toggle = NSMenuItem(title: "唤起/收起 Quick Panel (⌥⇧P)", action: #selector(toggleFromMenu), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        let toggleMode = NSMenuItem(title: "切换 常驻对比 / 真实失焦态", action: #selector(toggleModeFromMenu), keyEquivalent: "")
        toggleMode.target = self
        menu.addItem(toggleMode)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出原型程序", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    @objc private func toggleFromMenu() {
        if panelVisible {
            dismissPanels()
        } else {
            showPanels(captureHost: true)
        }
    }

    @objc private func toggleModeFromMenu() {
        toggleEphemeralMode()
    }

    @objc func quitApp() {
        monitors.forEach(NSEvent.removeMonitor)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        telemetryTimer?.invalidate()
        NSApp.terminate(nil)
    }

    private func installHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let ctrl = Unmanaged<PrototypeController>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in
                if ctrl.panelVisible {
                    ctrl.dismissPanels()
                } else {
                    ctrl.showPanels(captureHost: true)
                }
            }
            return noErr
        }, 1, &eventType, selfPtr, &hotKeyHandler)

        let id = EventHotKeyID(signature: 0x43435052, id: 1) // 'CCPR'
        RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(optionKey | shiftKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private func startTelemetryTimer() {
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let tel = self.store.telemetry
                tel.appIsActive = NSApp.isActive
                tel.imeHasMarkedText = self.searchEditor?.hasMarkedText() == true
                if self.mainWindow.isKeyWindow {
                    tel.keyWindowName = "QuickPanel"
                } else if self.previewWindow.isKeyWindow {
                    tel.keyWindowName = "SidePreview"
                } else if self.deckWindow.isKeyWindow {
                    tel.keyWindowName = "PrototypeDeck"
                } else {
                    tel.keyWindowName = "外部宿主"
                }
            }
        }
    }
}
