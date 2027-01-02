import AppKit
import Carbon
@testable import CaretClipApp
import CaretClipCore
import Testing

struct TestAccess: AccessibilityProbe {
    var axTrusted = false
    var postEventAccess = false
    let isSecureEventInputEnabled = false

    func focusedElement() async -> AccessibilityFocus { AccessibilityFocus() }
    func requestAccess() { Issue.record("Unexpected permission request") }
    func resetAccessibility(bundleID _: String) async throws { Issue.record("Unexpected permission reset") }
}

private struct PausedProbe: FileExistenceProbing {
    let started: AsyncStream<Void>.Continuation
    let resume = DispatchSemaphore(value: 0)

    func fileExists(atPath _: String) -> Bool {
        started.finish()
        #expect(resume.wait(timeout: .now() + 5) == .success)
        return true
    }
}

private struct NoPosting: PasteEventPoster {
    func postPaste(keyCode _: CGKeyCode, ifCurrent _: @Sendable () -> Bool) async throws -> Bool {
        Issue.record("Unexpected paste event")
        return false
    }
}

@MainActor
struct QuickPanelIntegrationTests {
    private func key(_ code: CGKeyCode, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false,
                     window: NSWindow? = nil) throws -> NSEvent
    {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                      windowNumber: window?.windowNumber ?? 0, context: nil, characters: "",
                                      charactersIgnoringModifiers: "", isARepeat: repeating, keyCode: code))
    }

    @Test func changingTheCurrentApplicationDuringOptionVCancelsReleasePaste() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let host = ClipSource.application(bundleID: "org.example", displayName: "Editor")
        for title in ["old", "new"] {
            try await store.save(CapturedClip(payload: .plainText(title), source: host, copiedAt: TestClock().now))
        }
        let keyboard = SystemKeyboardLayoutKeyCodeResolver()
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        let input = QuickPanelInput(panel: panel, keyboard: keyboard)
        var preferences = AppPreferences()
        preferences.showHistoryShortcut = HotKeyBinding(carbonKeyCode: kVK_ANSI_V, carbonModifiers: optionKey)
        panel.hotKeyDown(preferences: preferences, host: host)
        try await panel.refresh(in: store)
        panel.hotKeyDown()
        let code = try #require(keyboard.keyCode(for: "a", command: false))
        #expect(try input.handle(key(code, .option)))
        #expect(try input.handle(key(code, .option, repeating: true)))
        #expect(panel.source == host)
        try await panel.refresh(in: store)
        #expect(panel.modifiersReleased() == .handled)
        panel.preferences.sourceShortcut = .disabled
        #expect(try !input.handle(key(code, .option)))
        panel.preferences.sourceShortcut = .custom(HotKeyBinding(carbonKeyCode: kVK_ANSI_K, carbonModifiers: controlKey | optionKey))
        #expect(try input.handle(key(CGKeyCode(kVK_ANSI_K), [.control, .option])))
        #expect(panel.source == nil)
        try await store.close()
    }

    @Test func previewCommandsFromEitherWindowLeaveDeletionConfirmationFirstInEscapeOrder() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let clip = try await store.save(CapturedClip(payload: .plainText("needle"), source: .unknown, copiedAt: TestClock().now))
        try await store.setPinned(true, for: clip.id)
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        let keyboard = SystemKeyboardLayoutKeyCodeResolver()
        let input = QuickPanelInput(panel: panel, keyboard: keyboard)
        let main = PanelWindow()
        let side = PanelWindow()
        panel.open()
        panel.query = "needle"
        try await panel.refresh(in: store)
        let y = try #require(keyboard.keyCode(for: "y"))
        let g = try #require(keyboard.keyCode(for: "g"))
        #expect(try input.handle(key(CGKeyCode(kVK_Delete), .option, window: main)))
        #expect(try input.handle(key(y, .command, window: main)))
        #expect(panel.preview.mode == .locked)
        let scroll = PreviewTextScrollView(frame: side.frame)
        side.contentView = scroll
        scroll.textView.string = "needle needle"
        scroll.highlight(PreviewHighlights(scroll.textView.string, freeText: "needle"))
        for window in [main, side] {
            #expect(try input.handle(key(g, .command, window: window), onShortcut: scroll.jump))
            #expect(scroll.matchCount == "2/2")
            #expect(try input.handle(key(g, [.shift, .command], window: window), onShortcut: scroll.jump))
            #expect(scroll.matchCount == "1/2")
            #expect(try input.handle(key(CGKeyCode(kVK_ANSI_KeypadPlus), .command, window: window)))
        }
        #expect(panel.pendingDeletion == clip.id)
        #expect(try input.handle(key(CGKeyCode(kVK_Escape), window: side)))
        #expect(panel.pendingDeletion == nil && panel.preview.mode == .locked)
        #expect(try input.handle(key(y, .command, window: side)))
        #expect(panel.preview.mode == .hidden && panel.query == "needle")
        try await store.close()
    }

    @Test func previewScrollMovesByPointsOrViewportWithoutChangingHorizontalPosition() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 800))
        scroll.contentView.scroll(to: CGPoint(x: 40, y: 0))
        scroll.scrollPreview(up: false, page: false)
        #expect(scroll.contentView.bounds.origin == CGPoint(x: 40, y: 96))
        scroll.scrollPreview(up: false, page: true)
        #expect(scroll.contentView.bounds.origin == CGPoint(x: 40, y: 266))
        scroll.scrollPreview(up: true, page: true)
        #expect(scroll.contentView.bounds.origin == CGPoint(x: 40, y: 96))
    }

    @Test func controllerObservesSourceAndQueryIndependentlyAcrossSameClipUpdates() async throws {
        try await AppServicesTests().withApp { app in
            let host = ClipSource.application(bundleID: "org.example", displayName: "Editor")
            let target = try await app.store.save(CapturedClip(payload: .plainText("search needle"), source: host, copiedAt: app.clock.now))
            try await app.store.save(CapturedClip(payload: .plainText("search other"), source: .unknown, copiedAt: app.clock.now))
            let panel = app.panel
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            @MainActor func waitForResults() async throws {
                let deadline = ContinuousClock.now + .seconds(5)
                while panel.isRefreshing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
                try #require(!panel.isRefreshing)
            }
            panel.open(host: host)
            controller.synchronize()
            try await waitForResults()
            #expect(panel.hits.count == 2)
            panel.handle(.currentApp)
            try await waitForResults()
            #expect(panel.hits.map(\.id) == [target.id])
            panel.handle(.togglePreview)
            for term in ["search", "needle", ""] {
                panel.query = term
                try await waitForResults()
                #expect(panel.selectedID == target.id && panel.preview.mode == .locked)
                #expect(controller.preview.query.freeText == term)
            }
            panel.handle(.currentApp)
            try await waitForResults()
            #expect(panel.hits.count == 2 && panel.selectedID == target.id)
        }
    }

    @Test func sourceMenuCountsFirstAttributionAndReplacesAllTypedSources() async throws {
        _ = NSApplication.shared
        try await AppServicesTests().withApp { app in
            let panel = app.panel
            let input = QuickPanelInput(panel: panel, keyboard: app.keyboard)
            let browser = ClipSource.application(bundleID: "org.browser", displayName: "Browser")
            let host = ClipSource.application(bundleID: "org.editor", displayName: "Editor")
            for (text, source) in [("token", browser), ("token", host), ("another", browser), ("other", .unknown)] {
                try await app.store.save(CapturedClip(payload: .plainText(text), source: source, copiedAt: app.clock.now))
            }
            panel.open(host: host)
            panel.query = "app:editor token app:unknown"
            let menu = try await input.sourceMenu(app.store.sourceGroups())
            let items = menu.items.filter { !$0.isSeparatorItem }
            #expect(items.map(\.title) == [L10n.string("panel.currentApp", "Editor"), L10n.string("panel.allSources"),
                                           "Browser  (2)", "\(L10n.string("panel.unknownSource"))  (1)"])
            try menu.performActionForItem(at: #require(menu.items.firstIndex { $0.title.contains("Browser") }))
            try await panel.refresh(in: app.store)
            #expect(panel.query == "token" && panel.source == browser && panel.hits.count == 1)
            input.chooseSource(browser, toggle: true)
            #expect(panel.source == nil && panel.query == "token")
            panel.query = "app:browser token app:"
            menu.performActionForItem(at: 1)
            #expect(panel.query == "token" && panel.source == nil)
            panel.close()
            panel.open(host: .unknown)
            let empty = input.sourceMenu([])
            #expect(empty.items.map(\.title) == [L10n.string("panel.allSources")])
        }
    }

    @Test func sourceShortcutPreservesCommittedFreeTextAndTheNativeSelection() throws {
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        let host = ClipSource.application(bundleID: "org.example", displayName: "Editor")
        panel.open(host: host)
        panel.setSource(.unknown)
        let input = QuickPanelInput(panel: panel, keyboard: SystemKeyboardLayoutKeyCodeResolver())
        let window = PanelWindow()
        let field = input.makeField()
        window.contentView = field
        input.focus()
        let editor = try #require(input.editor)
        let insertion = NSRange(location: NSNotFound, length: 0)
        editor.insertText("🍎 app:", replacementRange: insertion)
        #expect(panel.query == "🍎 app:" && panel.source == .unknown)
        editor.setMarkedText("访达", selectedRange: NSRange(location: 2, length: 0), replacementRange: insertion)
        #expect(!input.send(.currentApp))
        input.chooseSource(host)
        #expect(panel.query == "🍎 app:" && panel.source == .unknown)
        editor.insertText("访达  账单 app:\"Visual Studio Code\" end", replacementRange: insertion)
        let original = "🍎 app:访达  账单 app:\"Visual Studio Code\" end"
        #expect(panel.query == original && panel.source == nil)
        editor.setSelectedRange((original as NSString).range(of: "账单"))
        #expect(input.send(.currentApp))
        #expect(panel.source == host && panel.query == "🍎 账单 end")
        #expect(editor.string == "🍎 账单 end")
        #expect(editor.selectedRange() == NSRange(location: 3, length: 2))
        #expect(input.editor === editor)
        #expect(input.send(.currentApp))
        #expect(panel.source == nil && editor.selectedRange() == NSRange(location: 3, length: 2))
    }

    @Test func longSourceNamesLeaveRoomForTheSameSearchEditorInTheNarrowPanel() async throws {
        try await AppServicesTests().withApp { app in
            let controller = QuickPanelController(app: app)
            let input = controller.input
            let window = PanelWindow()
            defer {
                window.contentView = nil
                controller.dismiss()
            }
            app.panel.open()
            window.host(QuickPanelView(controller: controller))
            let content = try #require(window.contentView)
            content.layoutSubtreeIfNeeded()
            input.focus()
            let editor = try #require(input.editor)
            let field = try #require(editor.delegate as? NSTextField)
            #expect(content.bounds.width == 340)
            let width = field.bounds.width
            #expect(field.placeholderString?.contains("app:") == true)
            for name in ["A Very Long Application Name", "非常长的应用程序名称"] {
                input.chooseSource(.application(bundleID: "org.example", displayName: String(repeating: name, count: 10)))
                content.layoutSubtreeIfNeeded()
                #expect(input.editor === editor)
                #expect(field.placeholderString == L10n.string("panel.searchInSource"))
                #expect(field.bounds.width >= 150)
                #expect(abs(width - field.bounds.width - 110) < 1)
            }
        }
    }

    @Test func emptyPanelIdentifiesMissingSourcesCategoriesAndWordsAndKeepsTheNextEscapeHint() async throws {
        try await AppServicesTests().withApp { app in
            let name = String(repeating: "编辑器 Editor ", count: 30)
            let host = ClipSource.application(bundleID: "org.example", displayName: name)
            let panel = app.panel
            panel.open(host: host)
            panel.handle(.currentApp)
            try await panel.refresh(in: app.store)
            #expect(panel.emptyMessage.title == L10n.string("panel.emptySource", name))
            #expect(panel.emptyMessage.hint == L10n.string("panel.clearSourceHint"))
            let saved = try await app.store.save(CapturedClip(payload: .plainText("invoice"), source: host, copiedAt: app.clock.now))
            panel.filter = .files
            try await panel.refresh(in: app.store)
            #expect(panel.emptyMessage.title == L10n.string("panel.emptyFilters"))
            panel.query = "unmatched app:"
            try await panel.refresh(in: app.store)
            #expect(panel.emptyMessage.title == L10n.string("panel.noMatches", "unmatched"))
            #expect(panel.emptyMessage.hint == L10n.string("panel.clearSearchHint"))
            panel.handle(.escape)
            panel.filter = .all
            try await panel.refresh(in: app.store)
            try await panel.performDelete(saved.id, confirmed: false, store: app.store)
            try await panel.refresh(in: app.store)
            #expect(panel.source == host && panel.hits.isEmpty)
            #expect(panel.emptyMessage.title == L10n.string("panel.emptySource", name))
            panel.query = "invoice app:unknown"
            try await panel.refresh(in: app.store)
            #expect(panel.emptyMessage.title == L10n.string("panel.emptySource", "unknown"))
            #expect(panel.emptyMessage.hint == L10n.string("panel.clearSearchHint"))
        }
    }

    @Test func onlyAFreshBackspaceInAnEmptyUnmarkedEditorRemovesTheSource() throws {
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        panel.open()
        panel.setSource(.unknown)
        let keyboard = SystemKeyboardLayoutKeyCodeResolver()
        let input = QuickPanelInput(panel: panel, keyboard: keyboard)
        let window = PanelWindow()
        let field = input.makeField()
        window.contentView = field
        input.focus()
        let editor = try #require(input.editor)
        let backspace = try key(CGKeyCode(kVK_Delete), window: window)
        editor.setMarkedText("p", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!input.handle(backspace))
        for character: Character in ["g", "y"] {
            let code = try #require(keyboard.keyCode(for: character))
            #expect(try !input.handle(key(code, .command, window: window)))
        }
        editor.unmarkText()
        panel.query = "p"
        editor.setSelectedRange(NSRange(location: 0, length: 1))
        #expect(!input.handle(backspace))
        editor.deleteBackward(nil)
        #expect(editor.string.isEmpty)
        panel.query = ""
        #expect(try !input.handle(key(CGKeyCode(kVK_Delete), repeating: true, window: window)))
        #expect(panel.source == .unknown)
        #expect(input.handle(backspace))
        #expect(panel.source == nil)
    }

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

    @Test func unreadableDeepTextEndsRefreshAndAllowsAnotherSearch() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let text = String(repeating: "x", count: 66000) + " invoice"
        let clip = try await store.save(CapturedClip(payload: .plainText(text), source: .unknown, copiedAt: TestClock().now))
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.togglePreview)
        let files = FileManager.default
        let urls = files.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]
        let blob = try #require(urls?.first { $0.pathExtension == "txt" })
        try files.removeItem(at: blob)
        try files.createDirectory(at: blob, withIntermediateDirectories: false)
        panel.query = "invoice"
        await #expect(throws: (any Error).self) { try await panel.refresh(in: store) }
        #expect(!panel.isRefreshing && panel.selectedID == nil)
        #expect(panel.preview.mode == .hidden)
        #expect(panel.emptyMessage.title == L10n.string("storage.error"))
        panel.query = "x"
        try await panel.refresh(in: store)
        #expect(panel.selectedID == clip.id)
        try await store.close()
    }

    @Test func changingSourcesDuringFileProbeCancelsPasteEvenWhenReturningToTheSameClip() async throws {
        let root = URL.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
        defer { board.releaseGlobally() }
        let pipeline = CapturePipeline(pasteboard: SystemPasteboardClient(board), clock: TestClock())
        let (started, signal) = AsyncStream<Void>.makeStream()
        let probe = PausedProbe(started: signal)
        let coordinator = PasteCoordinator(pipeline: pipeline, accessibility: TestAccess(axTrusted: true, postEventAccess: true),
                                           resolver: SystemKeyboardLayoutKeyCodeResolver(), poster: NoPosting(), files: probe)
        let file = FileSnapshot(path: "/tmp/a", displayName: "a", isDirectory: false, utTypeIdentifier: "public.text")
        let clip = try await store.save(CapturedClip(payload: .fileList([file]), source: .unknown, copiedAt: TestClock().now))
        let panel = QuickPanelState(clock: TestClock(), scheduler: SystemScheduler())
        panel.open()
        panel.setSource(.unknown)
        try await panel.refresh(in: store)
        let count = board.changeCount
        let paste = Task {
            try await panel.performPaste(clip.id, action: .original, forcePaste: true, store: store, coordinator: coordinator) {
                Issue.record("Stale request dismissed the panel")
            }
        }
        for await _ in started {}
        panel.setSource(nil)
        panel.setSource(.unknown)
        try await panel.refresh(in: store)
        probe.resume.signal()
        await #expect(throws: CancellationError.self) { try await paste.value }
        #expect(board.changeCount == count)
        #expect(panel.isVisible && panel.selectedID == clip.id)
        #expect(try await store.load(clip.id)?.clip.pasteCount == 0)
        try await store.close()
    }

    @Test func privateBoardSearchToPlainTextPasteDismissesAndRecordsOneReuse() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ClipStore(dataDirectory: root, thumbnailDirectory: root.appending(component: "thumbs"), clock: TestClock())
        let board = NSPasteboard(name: .init("CaretClip.\(UUID())"))
        defer { board.releaseGlobally() }
        let pipeline = CapturePipeline(pasteboard: SystemPasteboardClient(board), clock: TestClock())
        let coordinator = PasteCoordinator(pipeline: pipeline, accessibility: TestAccess(),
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
        let preview = await PreviewText.prepare(payload, formatted: true, missing: []).document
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

    @Test func previewTextSwitchesRichRepresentationWithoutChangingPayload() async throws {
        let rtf = Data(#"{\rtf1\ansi\b Title\b0}"#.utf8)
        let html = Data("<script>hidden</script><strong>Title</strong>".utf8)
        for payload in [ClipPayload.richText(plainText: "plain", rtf: rtf, html: nil),
                        .richText(plainText: "plain", rtf: nil, html: html)]
        {
            let rich = await PreviewText.prepare(payload, formatted: true, missing: [])
            #expect(rich.document.string == "Title")
            #expect(rich.searchable == "Title")
            let font = try #require(rich.document.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            #expect(font.fontDescriptor.symbolicTraits.contains(.bold))
            let plain = await PreviewText.prepare(payload, formatted: false, missing: [])
            #expect(plain.document.string == "plain")
            #expect(plain.searchable == "plain")
            #expect(payload.plainText == "plain")
        }
    }
}

extension QuickPanelIntegrationTests {
    @Test func previewStrikesOnlyMissingFileSnapshots() async throws {
        let files = ["first", "last"].map {
            FileSnapshot(path: "/tmp/\($0)", displayName: $0, isDirectory: false, utTypeIdentifier: "public.text")
        }
        let text = await PreviewText.prepare(.fileList(files), formatted: true, missing: IndexSet(integer: 1)).document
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
