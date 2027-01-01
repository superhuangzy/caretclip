import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

struct DeniedAccess: AccessibilityProbe {
    let axTrusted = false
    let postEventAccess = false
    let isSecureEventInputEnabled = false

    func focusedElement() async -> AccessibilityFocus { AccessibilityFocus() }
    func requestAccess() { Issue.record("Unexpected permission request") }
    func resetAccessibility(bundleID _: String) async throws { Issue.record("Unexpected permission reset") }
}

private struct NoPosting: PasteEventPoster {
    func postPaste(keyCode _: CGKeyCode, ifCurrent _: @Sendable () -> Bool) async throws -> Bool {
        Issue.record("Unexpected paste event")
        return false
    }
}

@MainActor
struct QuickPanelIntegrationTests {
    @Test func focusQueryAcceptsOnlyOnTimeGeometryAndIgnoresLateReplies() async throws {
        let focus = AccessibilityFocus(caret: CGRect(x: 10, y: 12, width: 0, height: 16))
        for latency in [199, 200, 201] {
            let clock = AdvancingClock()
            let result = await SystemAccessibilityProbe.queryFocus(clock: clock) { deadline, reply in
                #expect(deadline == clock.origin + .milliseconds(200))
                clock.advance(.milliseconds(latency))
                reply(focus)
            }
            #expect(result == (latency < 200 ? focus : AccessibilityFocus()))
        }
        let stalled = AdvancingClock()
        var delayed: (@Sendable (AccessibilityFocus) -> Void)?
        let result = await SystemAccessibilityProbe.queryFocus(clock: stalled) { _, reply in delayed = reply }
        #expect(stalled.now == stalled.origin + .milliseconds(200))
        #expect(result == AccessibilityFocus())
        let reply = try #require(delayed)
        reply(focus)

        let cancelled = Task {
            await SystemAccessibilityProbe.queryFocus(clock: AdvancingClock()) { _, completion in
                withUnsafeCurrentTask { $0?.cancel() }
                completion(focus)
            }
        }
        #expect(await cancelled.value == AccessibilityFocus())
    }

    @Test func cancellingPlacementInvalidatesQueuedHotKeysButAllowsTheNextShortPress() async {
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        let queue = PanelEventQueue()
        let (placing, started) = AsyncStream<Void>.makeStream()
        let (placement, finish) = AsyncStream<Void>.makeStream()
        var effects: [QuickPanelEffect] = []
        queue.enqueue {
            effects.append(panel.hotKeyDown())
            started.finish()
            for await _ in placement {}
        }
        for await _ in placing {}
        queue.enqueue { effects.append(panel.hotKeyDown()) }
        queue.enqueue { effects.append(panel.modifiersReleased()) }
        panel.close()
        queue.cancelPending()
        finish.finish()
        await queue.pending?.value
        #expect(effects == [.open])
        #expect(!panel.isVisible)

        queue.enqueue { effects.append(panel.hotKeyDown()) }
        queue.enqueue { effects.append(panel.modifiersReleased()) }
        await queue.pending?.value
        #expect(effects == [.open, .open, .handled])
        #expect(panel.phase == .toggle)
    }

    @Test func privateBoardSearchToPlainTextPasteDismissesAndRecordsOneReuse() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
        defer { board.releaseGlobally() }
        let pipeline = CapturePipeline(pasteboard: SystemPasteboardClient(board), clock: TestClock())
        let coordinator = PasteCoordinator(pipeline: pipeline, accessibility: DeniedAccess(),
                                           resolver: SystemKeyboardLayoutKeyCodeResolver(), poster: NoPosting(), files: SystemFileExistenceProber())
        let body = "剪贴板 history"
        board.clearContents()
        #expect(board.setString(body, forType: .string))
        #expect(board.setData(Data("<b>\(body)</b>".utf8), forType: .html))
        let capture = try #require(await pipeline.pollNow())
        let clip = try await store.save(capture)
        #expect(clip.kind == .richText)

        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        panel.open()
        panel.query = "history jtb"
        try await panel.refresh(in: store)
        guard case let .paste(id, action, force) = panel.handle(.shiftEnter) else {
            Issue.record("Missing paste action")
            return
        }
        var dismissed = false
        let outcome = try await panel.performPaste(id, action: action, forcePaste: force, store: store, coordinator: coordinator) {
            #expect(board.string(forType: .string) == body)
            #expect(board.data(forType: .html) == nil)
            dismissed = true
        }
        #expect(outcome == .copied(skippedFiles: 0, showPasteHint: true))
        #expect(dismissed)
        #expect(!panel.isVisible)
        #expect(try await store.load(clip.id)?.clip.pasteCount == 1)
        #expect(await pipeline.pollNow() == nil)
        try await store.close()
    }
}

extension QuickPanelIntegrationTests {
    @Test func tableCellsRemainSeparateAndStylesUseUTF16Offsets() async throws {
        let html = Data("<table><tr><th>中文🚀</th> <th>值</th></tr><tr><td>12</td><td><b>34</b></td></tr></table>".utf8)
        let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
        defer { board.releaseGlobally() }
        let pipeline = CapturePipeline(pasteboard: SystemPasteboardClient(board), clock: TestClock())
        board.clearContents()
        try #require(board.setData(html, forType: .html))
        let payload = try #require(await pipeline.pollNow()?.payload)
        #expect(payload.plainText == "中文🚀\t值\n12\t34")
        let preview = await PreviewText.prepare(payload, formatted: true, missing: [])
        #expect(preview.string.trimmingCharacters(in: .whitespacesAndNewlines) == payload.plainText)
        let position = (preview.string as NSString).range(of: "34").location
        try #require(position != NSNotFound)
        let font = try #require(preview.attribute(.font, at: position, effectiveRange: nil) as? NSFont)
        #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test func formattedWhitespaceUsesTheSameVisibleControlsWithoutAlteringRichBytes() {
        let html = Data("<span> \t</span>".utf8)
        let payload = ClipPayload.richText(plainText: " \t", rtf: nil, html: html)
        for formatted in [true, false] {
            #expect(PreviewText.render(payload, formatted: formatted).string == "␠␉")
        }
        #expect(payload.components.map(\.data) == [Data(" \t".utf8), html])
    }

    @Test func previewTextSwitchesRichRepresentationWithoutChangingPayload() throws {
        let rtf = Data(#"{\rtf1\ansi\b Title\b0}"#.utf8)
        let html = Data("<script>hidden</script><strong>Title</strong>".utf8)
        for payload in [ClipPayload.richText(plainText: "plain", rtf: rtf, html: nil),
                        .richText(plainText: "plain", rtf: nil, html: html)]
        {
            let rich = PreviewText.render(payload, formatted: true)
            #expect(rich.string == "Title")
            let font = try #require(rich.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
            #expect(PreviewText.render(payload, formatted: false).string == "plain")
            #expect(payload.plainText == "plain")
        }
    }
}

extension QuickPanelIntegrationTests {
    @Test func previewStrikesOnlyMissingFileSnapshots() throws {
        let files = ["first", "last"].map {
            FileSnapshot(path: "/tmp/\($0)", displayName: $0, isDirectory: false, utTypeIdentifier: "public.text")
        }
        let text = PreviewText.render(.fileList(files), formatted: true, missing: IndexSet(integer: 1))
        let first = (text.string as NSString).range(of: "first")
        let last = (text.string as NSString).range(of: "last")
        try #require(first.location != NSNotFound && last.location != NSNotFound)
        #expect(text.attribute(.strikethroughStyle, at: first.location, effectiveRange: nil) == nil)
        #expect(text.attribute(.strikethroughStyle, at: last.location, effectiveRange: nil) != nil)
    }
}

extension QuickPanelIntegrationTests {
    @Test func captureAndAccessRowsResizeWhileKeepingThePanelOnItsAnchor() {
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        panel.open()
        let size = panel.panelSize(capture: .active, access: .granted)
        #expect(size.width == 340)
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 900)
        var placement = PanelPlacement(anchor: .pointer(CGPoint(x: 1000, y: 600)),
                                       screen: PanelScreen(frame: frame, visibleFrame: frame), size: size)
        let expanded = panel.panelSize(capture: .paused(.ignoreNextCopy), access: .pendingRestart)
        #expect(expanded.height == size.height + 56)
        placement.resize(height: expanded.height)
        #expect(placement.frame.maxY == 594)
        #expect(placement.frame.maxX == 1192)
        #expect(placement.sidePreviewFrame.width == 348)
        #expect(placement.sidePreviewFrame.maxX < placement.frame.minX)
        panel.preferences.dismissedAccessibilityBuild = AppIdentity.buildVersion
        #expect(panel.panelSize(capture: .active, access: .notGranted) == size)
    }
}

extension QuickPanelIntegrationTests {
    @Test func pasteFeedbackCombinesSkippedFilesAndManualPasteOnlyWhenNeeded() {
        let hint = PasteOutcome.copied(skippedFiles: 2, showPasteHint: true).panelMessage
        #expect(hint?.contains(L10n.string("panel.skippedFiles", 2)) == true)
        #expect(hint?.contains("⌘V") == true)
        #expect(PasteOutcome.allFilesMissing.panelMessage?.contains("⇧↵") == true)
        #expect(PasteOutcome.pasted(skippedFiles: 0).panelMessage == nil)
        #expect(PasteOutcome.copied(skippedFiles: 0, showPasteHint: false).panelMessage == nil)
    }
}
