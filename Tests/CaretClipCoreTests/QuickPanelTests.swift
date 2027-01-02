import CaretClipCore
import Foundation
import ImageIO
import Testing

@MainActor
struct QuickPanelTests {
    let scheduler = FakeEnvironment()
    let panel: QuickPanelState
    let results: ClipSearchResults
    let pin: UUID
    let ordinary: [UUID]
    let store: ClipStore
    let fixture = ClipStoreTests()

    init() async throws {
        panel = QuickPanelState(clock: fixture.clock, scheduler: scheduler)
        store = try fixture.open()
        pin = try await store.save(fixture.capture(.plainText("match pin"))).id
        try await store.setPinned(true, for: pin)
        var ids: [UUID] = []
        for index in 1 ... 10 {
            try await ids.append(store.save(fixture.capture(.plainText("match \(index)"))).id)
        }
        ordinary = ids.reversed()
        results = try await store.searchPrefix("")
    }

    @Test func typedSourceKeepsPinnedSectionsButStillAcceptsSpaces() async throws {
        panel.open()
        panel.query = "app:编辑"
        try await panel.refresh(in: store)
        #expect(!panel.isSearching)
        #expect(panel.selectedID == ordinary.first)
        #expect(panel.slots == Array(ordinary.prefix(9)))
        #expect(panel.handle(.spaceDown) == .passThrough)
        panel.query = "app:"
        #expect(panel.handle(.spaceDown) == .passThrough)
    }

    @Test func mixedRowsSectionsAndBannersUseTheSameBoundedPanelHeight() async throws {
        panel.open()
        #expect(panel.panelSize(capture: .active, access: .granted) == CGSize(width: 340, height: 198))
        try await store.save(fixture.image(width: 5, height: 7))
        try await store.save(fixture.image(width: 5, height: 8))
        let mixed = try await store.searchPrefix("app:编辑", limit: 4)
        panel.query = "app:编辑"
        panel.apply(mixed, query: panel.query, filter: .all)
        #expect(panel.recentSectionID == panel.hits[1].id)
        #expect(panel.hits.map { $0.rowHeight(filter: .all) } == [28, 48, 48, 28])
        #expect(panel.panelSize(capture: .active, access: .granted).height == 268)
        panel.handle(.first)
        #expect(panel.panelSize(capture: .active, access: .granted).height == 268)
        panel.handle(.delete)
        #expect(panel.panelSize(capture: .paused(.manual), access: .notGranted).height == 352)
        panel.filter = .images
        try await panel.refresh(in: store)
        #expect(panel.recentSectionID == nil)
        #expect(panel.panelSize(capture: .active, access: .granted).height == 216)
        let text = results.hits[0]
        var reads = 0
        let rows = (0 ..< 50000).lazy.map { _ in
            reads += 1
            return text
        }
        #expect(rows.listHeight(filter: .all, hasSection: false) == 316)
        #expect(reads == 11)
    }

    @Test func currentHostTogglesByIdentityAndOnlyRealChangesDisarmCycle() async throws {
        let host = ClipSource.application(bundleID: "org.example", displayName: "Editor")
        let own = ClipSource.application(bundleID: AppIdentity.current.bundleID, displayName: "CaretClip")
        for ignored in [ClipSource.unknown, own] {
            panel.hotKeyDown(host: ignored)
            panel.apply(results, query: "", filter: .all)
            panel.hotKeyDown(host: host)
            panel.handle(.currentApp)
            #expect(panel.host == nil)
            #expect(panel.modifiersReleased() == .paste(ordinary[1], .original, forcePaste: true))
            panel.close()
        }
        panel.hotKeyDown(host: host)
        panel.apply(results, query: "", filter: .all)
        panel.hotKeyDown()
        #expect(panel.handle(.currentApp, hasMarkedText: true) == .passThrough)
        #expect(panel.phase == .cycling)
        panel.handle(.currentApp)
        #expect(panel.source == host)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == ordinary.first)
        #expect(panel.modifiersReleased() == .handled)
        panel.toggleSource(.application(bundleID: "org.example", displayName: "编辑"))
        #expect(panel.source == nil)
        panel.setSource(.unknown)
        try await panel.refresh(in: store)
        #expect(panel.source == .unknown)
        #expect(panel.hits.isEmpty)
        panel.close()
        panel.open()
        #expect(panel.source == nil && panel.host == nil)
    }

    @Test func openingUsesOrdinaryHistoryAndKeepsPinnedSlotsEmpty() async throws {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.isVisible)
        #expect(panel.selectedID == ordinary.first)
        #expect(panel.hits.first?.id == pin)
        #expect(panel.slots == Array(ordinary.prefix(9)))
        panel.filter = .pinned
        try await panel.apply(store.searchPrefix("", filter: .pinned), query: "", filter: .pinned)
        #expect(panel.selectedID == pin)
        #expect(panel.slots.isEmpty)
        panel.close()
        #expect(!panel.isVisible)
        #expect(panel.filter == .all)
        #expect(panel.selectedID == nil)
        #expect(panel.hits.isEmpty)
    }

    @Test(arguments: [42, 50, 75])
    func pinnedFirstPageStillStartsCycleAtTheNewestOrdinaryClip(pins: Int) async throws {
        for index in 1 ..< pins {
            var item = fixture.capture(.plainText("pin \(index)"))
            item.clip.pinnedAt = fixture.clock.now
            try await store.save(item)
        }
        panel.hotKeyDown()
        try await panel.apply(store.searchPrefix("", limit: .max), query: "", filter: .all)
        #expect(panel.selectedID == ordinary.first)
        #expect(panel.slots == Array(ordinary.prefix(9)))
        panel.hotKeyDown()
        try await panel.refresh(in: store)
        #expect(panel.selectedID == ordinary[1])
    }
}

extension QuickPanelTests {
    @Test func visiblePanelFollowsCapturePinEvictionAndClearWithItsCurrentFilter() async throws {
        try await store.warmSearch()
        panel.open()
        panel.filter = .text
        let added = fixture.capture(.plainText("selection fragment"))
        var updates = 0
        for try await result in store.search("", filter: panel.filter, limit: .max, live: true) {
            panel.apply(result, query: "", filter: .text)
            updates += 1
            switch updates {
            case 1:
                #expect(panel.counts[.text] == 11)
                try await store.save(added)
            case 2:
                #expect(panel.slots.first == added.clip.id)
                #expect(panel.counts[.text] == 12)
                try await store.setPinned(true, for: added.clip.id)
            case 3:
                #expect(panel.counts[.pinned] == 2)
                #expect(panel.slots.first == ordinary[0])
                panel.handle(.down)
                panel.handle(.spaceDown)
                panel.handle(.spaceUp)
                #expect(panel.preview.mode == .locked)
                try await store.applyRetention(RetentionPolicy(countLimit: 1))
            case 4:
                #expect(panel.preview.mode == .hidden)
                #expect(panel.selectedID == ordinary.first)
                #expect(panel.slots == [ordinary[0]])
                try await store.clear(.all)
            case 5:
                #expect(panel.hits.isEmpty && panel.slots.isEmpty && panel.selectedID == nil)
                #expect(panel.counts[.text] == 0)
                try await store.close()
            default:
                Issue.record("Unexpected refresh")
                return
            }
        }
        #expect(updates == 5)
    }

    @Test func lockedPreviewKeepsItsIDWhileRefreshingButNeverActsOnOldResults() async throws {
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.last)
        let selected = try #require(panel.selectedID)
        panel.handle(.togglePreview)
        panel.query = "match"
        #expect(panel.isRefreshing)
        #expect(panel.selectedID == selected)
        #expect(panel.handle(.enter) == .handled)
        #expect(panel.handle(.slot(1, plainText: false)) == .handled)
        #expect(panel.handle(.delete) == .handled)
        #expect(panel.handle(.click(selected)) == .handled)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == selected && panel.preview.mode == .locked)
        panel.query = "match pin"
        try await panel.refresh(in: store)
        #expect(panel.selectedID == pin && panel.preview.mode == .locked)
        panel.handle(.delete)
        panel.filter = .text
        #expect(panel.pendingDeletion == nil)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == pin && panel.preview.mode == .locked)
        panel.setSource(.unknown)
        try await panel.refresh(in: store)
        #expect(!panel.isRefreshing && panel.source == .unknown)
        #expect(panel.selectedID == nil && panel.preview.mode == .hidden)
    }

    @Test func manualSelectionSurvivesClosingTheFilteredPreviewAndAnUnrelatedCopy() async throws {
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.down)
        panel.handle(.togglePreview)
        panel.setSource(.application(bundleID: "org.example", displayName: "编辑"))
        try await panel.refresh(in: store)
        panel.handle(.escape)
        try await store.save(fixture.capture(.plainText("other"), source: .unknown))
        try await panel.refresh(in: store)
        #expect(panel.preview.mode == .hidden)
        #expect(panel.handle(.enter) == .paste(ordinary[1], .original))
    }

    @Test func refiningAQueryKeepsThePreviewLockedUntilTheFinalPageIsEmpty() async throws {
        let text = "ab" + String(repeating: "x", count: 600) + " abc"
        let clip = try await store.save(fixture.capture(.plainText(text)))
        panel.open()
        try await panel.refresh(in: store)
        try #require(panel.selectedID == clip.id)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        try #require(panel.preview.mode == .locked)
        panel.query = "ab"
        try await panel.refresh(in: store)
        panel.query = "abc"
        try await panel.refresh(in: store)
        #expect(panel.selectedID == clip.id)
        #expect(panel.preview.mode == .locked)
        panel.query = "abcd"
        try await panel.refresh(in: store)
        #expect(panel.selectedID == nil)
        #expect(panel.preview.mode == .hidden)
    }

    @Test func liveUpdatesKeepAnUnchangedDeepSelectionAndItsLockedPreview() async throws {
        let clip = try await store.save(fixture.capture(.plainText(String(repeating: "x", count: 600) + "hiddenneedle")))
        try await store.save(fixture.capture(.plainText("hiddenneedle")))
        try await store.warmSearch()
        panel.open()
        panel.apply(results, query: "", filter: .all)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        panel.query = "hiddenneedle"
        var updates = store.search(panel.query, live: true).makeAsyncIterator()
        let prefix = try #require(try await updates.next())
        panel.apply(prefix, query: panel.query, filter: .all)
        let full = try #require(try await updates.next())
        panel.apply(full, query: panel.query, filter: .all)
        if panel.selectedID != clip.id { panel.handle(.down) }
        #expect(panel.selectedID == clip.id)
        #expect(panel.preview.mode == .locked)
        try await store.save(fixture.capture(.plainText("unrelated")))
        let next = try #require(try await updates.next())
        panel.apply(next, query: panel.query, filter: .all)
        #expect(panel.selectedID == clip.id)
        #expect(panel.preview.mode == .locked)
        try await store.close()
    }

    @Test func emptyColdAndHotPrefixesAreNotFinalEmptyStates() async throws {
        let deep = try await store.save(fixture.capture(.plainText(String(repeating: "x", count: 650) + " distant")))
        panel.open()
        panel.query = "distant"
        for try await page in store.search(panel.query) {
            panel.apply(page, query: panel.query, filter: .all)
            if page.hits.isEmpty { #expect(panel.isRefreshing) }
        }
        #expect(!panel.isRefreshing && panel.selectedID == deep.id)
        panel.query = "absent"
        try await panel.refresh(in: store)
        #expect(!panel.isRefreshing && panel.hits.isEmpty)
    }

    @Test func latePagesCannotPublishAfterSameTextSourceOrSessionReentry() async throws {
        panel.open()
        panel.query = "match"
        let first = panel.queryRevision
        async let stale = store.searchPrefix("match", limit: 1)
        panel.query = "missing"
        panel.query = "match"
        try await panel.apply(stale, query: "match", filter: .all, revision: first)
        #expect(panel.isRefreshing && panel.selectedID == nil)
        try await panel.refresh(in: store)
        #expect(panel.hits.count == 11 && !panel.isRefreshing)
        let second = panel.queryRevision
        panel.setSource(.unknown)
        panel.setSource(nil)
        panel.apply(results, query: "match", filter: .all, revision: second)
        #expect(panel.isRefreshing && panel.hits.isEmpty)
        let third = panel.queryRevision
        panel.close()
        panel.open()
        panel.query = "match"
        panel.apply(results, query: "match", filter: .all, revision: third)
        #expect(panel.isRefreshing && panel.handle(.enter) == .handled)
    }

    @Test func searchRanksAcrossSectionsAndRejectsStalePages() async throws {
        panel.open()
        panel.query = "match"
        let matches = try await store.searchPrefix("match")
        panel.apply(matches, query: "match", filter: .all)
        #expect(panel.isSearching)
        #expect(panel.selectedID == matches.hits.first?.id)
        #expect(panel.slots == Array(matches.hits.prefix(9).map(\.id)))
        #expect(panel.slots.contains(pin))
        #expect(panel.counts[.text] == 11)
        panel.filter = .images
        panel.apply(matches, query: "match", filter: .all)
        #expect(panel.hits.isEmpty)
        panel.filter = .all
        panel.query = " "
        panel.apply(matches, query: "match", filter: .all)
        #expect(panel.selectedID == nil)
        panel.apply(results, query: " ", filter: .all)
        #expect(!panel.isSearching)
        #expect(panel.selectedID == ordinary.first)
        panel.close()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.query == "")
        #expect(panel.hits.isEmpty)
    }
}

extension QuickPanelTests {
    @Test func keyboardNavigationLocksStationaryHoverAndKeepsSelectionAcrossRefresh() {
        let pointer = CGPoint(x: -80, y: 60)
        panel.open(pointer: pointer)
        panel.apply(results, query: "", filter: .all)
        panel.hover(pin, at: pointer)
        #expect(panel.selectedID == ordinary[0])
        #expect(panel.handle(.up, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.down, characterPickerVisible: true) == .passThrough)
        #expect(panel.selectedID == ordinary[0])
        #expect(panel.handle(.up) == .handled)
        #expect(panel.selectedID == pin)
        panel.handle(.controlP)
        #expect(panel.selectedID == ordinary.last)
        panel.handle(.controlN)
        #expect(panel.selectedID == pin)
        panel.handle(.down)
        panel.hover(pin, at: pointer)
        #expect(panel.selectedID == ordinary[0])
        let moved = CGPoint(x: -60, y: 60)
        panel.hover(ordinary[4], at: moved)
        #expect(panel.selectedID == ordinary[4])
        panel.handle(.up, pointer: moved)
        panel.hover(pin, at: moved)
        panel.apply(results, query: "", filter: .all)
        #expect(panel.selectedID == ordinary[3])
        panel.hover(pin, at: pointer)
        #expect(panel.selectedID == pin)
    }

    @Test func jumpKeysMoveDirectlyToFirstAndLastClipAndRespectComposition() {
        let pointer = CGPoint(x: -80, y: 60)
        panel.open(pointer: pointer)
        panel.apply(results, query: "", filter: .all)
        #expect(panel.handle(.first, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.last, characterPickerVisible: true) == .passThrough)
        #expect(panel.selectedID == ordinary[0])

        let initialRevision = panel.navigationRevision
        #expect(panel.handle(.last, pointer: pointer) == .handled)
        #expect(panel.selectedID == ordinary.last)
        #expect(panel.navigationTarget == ordinary.last)
        #expect(panel.navigationRevision == initialRevision + 1)

        #expect(panel.handle(.first, pointer: pointer) == .handled)
        #expect(panel.selectedID == pin)
        #expect(panel.navigationTarget == pin)
        #expect(panel.navigationRevision == initialRevision + 2)

        // Repeating jump at an endpoint still advances the scroll revision for manual scroll recovery.
        #expect(panel.handle(.first, pointer: pointer) == .handled)
        #expect(panel.selectedID == pin)
        #expect(panel.navigationRevision == initialRevision + 3)

        panel.hover(ordinary[2], at: pointer)
        #expect(panel.selectedID == pin)
        panel.filter = .files
        let emptyRevision = panel.navigationRevision
        #expect(panel.handle(.first) == .handled)
        #expect(panel.handle(.last) == .handled)
        #expect(panel.selectedID == nil)
        #expect(panel.navigationRevision == emptyRevision)
    }
}

extension QuickPanelTests {
    @Test func panelSearchIncludesOlderHistoryAndDeepMultiwordHits() async throws {
        let deep = "剪贴板" + String(repeating: "x", count: 600) + " ocean"
        let old = try await store.save(fixture.capture(.plainText(deep)))
        for index in 1 ... 101 {
            try await store.save(fixture.capture(.plainText("recent \(index)")))
        }
        panel.open()
        try await panel.refresh(in: store)
        #expect(panel.hits.count == 113)
        #expect(panel.hits.contains { $0.id == old.id })
        panel.query = "ocean jtb"
        panel.filter = .text
        try await panel.refresh(in: store)
        #expect(panel.hits.map(\.id) == [old.id])
        #expect(panel.selectedID == old.id)
        #expect(panel.counts[.text] == 1)
    }
}

extension QuickPanelTests {
    @Test func initialSelectionKeepsTopPinVisibleAndExplicitTargetsSurviveIncrementalSearch() {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.navigationTarget == nil)
        panel.handle(.down)
        #expect(panel.navigationTarget == ordinary[1])
        panel.handle(.slot(9, plainText: false))
        panel.apply(results, query: "", filter: .all)
        #expect(panel.selectedID == ordinary[8])
        panel.close()
        panel.open()
        panel.apply(results, query: "", filter: .all)
        panel.handle(.click(pin))
        panel.apply(results, query: "", filter: .all)
        #expect(panel.selectedID == pin)
    }
}

extension QuickPanelTests {
    @Test func escapeUnwindsCompositionConfirmationPreviewTextSourceThenPanel() async throws {
        let source = ClipSource.application(bundleID: "org.example", displayName: "Editor")
        panel.open()
        panel.filter = .text
        panel.setSource(source)
        panel.query = "match app:"
        try await panel.refresh(in: store)
        #expect(panel.rowAction(.delete, for: pin) == .confirmDelete(pin))
        #expect(panel.handle(.togglePreview, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.togglePreview) == .handled)
        #expect(panel.preview.mode == .locked)
        #expect(panel.handle(.optionDown) == .scrollPreview(up: false))
        #expect(panel.handle(.escape, characterPickerVisible: true) == .passThrough)
        #expect(panel.handle(.escape, hasMarkedText: true) == .passThrough)
        #expect(panel.pendingDeletion == pin)
        panel.handle(.escape)
        #expect(panel.pendingDeletion == nil && panel.preview.mode == .locked)
        panel.handle(.escape)
        #expect(panel.preview.mode == .hidden && panel.query == "match app:")
        panel.handle(.escape)
        #expect(panel.query.isEmpty && panel.source == source)
        panel.handle(.escape)
        #expect(panel.source == nil && panel.filter == .text)
        #expect(panel.handle(.escape) == .dismiss)
    }

    @Test func pinnedConfirmationNeverDeletesOrPastesThroughCompositionOrCancellation() {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.rowAction(.delete, for: pin) == .confirmDelete(pin))
        #expect(panel.pendingDeletion == pin)
        #expect(panel.handle(.enter, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.enter, characterPickerVisible: true) == .passThrough)
        #expect(panel.handle(.escape) == .handled)
        #expect(panel.pendingDeletion == nil)
        #expect(panel.isVisible)
        #expect(panel.handle(.delete) == .confirmDelete(pin))
        #expect(panel.handle(.enter) == .delete(pin, confirmed: true))
        #expect(panel.pendingDeletion == nil)
        #expect(panel.handle(.delete) == .confirmDelete(pin))
        panel.close()
        #expect(panel.pendingDeletion == nil)
    }
}

extension QuickPanelTests {
    @Test(arguments: [5, 6, 7, 8])
    func rotatedJPEGPreviewKeepsFullResolutionAndOriginalBytes(orientation: Int) async throws {
        let bytes = try encodedImage("public.jpeg", width: 640, height: 320, orientation: orientation)
        let board = FakePasteboard()
        let pipeline = CapturePipeline(pasteboard: board, clock: fixture.clock)
        board.copy([["public.jpeg": bytes]])
        let captured = try #require(await pipeline.pollNow())
        try await store.save(captured)
        panel.open()
        panel.filter = .images
        try await panel.refresh(in: store)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        let loaded = try await panel.loadPreview(in: store)
        #expect(loaded?.payload.components.first?.data == bytes)
        #expect(panel.preview.decodedImage?.originalPixelSize == CGSize(width: 320, height: 640))
        #expect(panel.preview.fullImage?.width == 320)
        #expect(panel.preview.fullImage?.height == 640)
        let bytesForRow = try #require(try await store.thumbnail(for: captured.clip.id))
        let source = try #require(CGImageSourceCreateWithData(bytesForRow as CFData, nil))
        let thumbnail = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(thumbnail.width == 160)
        #expect(thumbnail.height == 320)
    }

    @Test func imagePreviewSurvivesSameClipSearchButInvalidatesAReopenedDocument() async throws {
        let clip = try await store.save(fixture.image(width: 32, height: 24))
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.togglePreview)
        _ = try await panel.loadPreview(in: store)
        let image = try #require(panel.preview.fullImage)
        let revision = panel.preview.documentRevision
        panel.query = "png"
        try await panel.refresh(in: store)
        #expect(panel.selectedID == clip.id)
        #expect(panel.preview.fullImage === image && panel.preview.documentRevision == revision)
        panel.handle(.togglePreview)
        panel.handle(.togglePreview)
        #expect(panel.selectedID == clip.id && panel.preview.mode == .locked)
        #expect(panel.preview.fullImage == nil && panel.preview.documentRevision != revision)
    }

    @Test func imagePreviewLoadsFullCASPayloadOnlyOnDemandAndReleasesOnBothExits() async throws {
        let clip = try await store.save(fixture.image(width: 720, height: 450))
        panel.open()
        panel.filter = .images
        try await panel.refresh(in: store)
        #expect(try await panel.loadPreview(in: store) == nil)
        #expect(panel.preview.fullImage == nil)
        for closePanel in [false, true] {
            panel.handle(.spaceDown)
            panel.handle(.spaceUp)
            #expect(try await panel.loadPreview(in: store)?.clip.id == clip.id)
            #expect(panel.preview.fullImage?.width == 720)
            if closePanel {
                panel.close()
            } else {
                panel.handle(.escape)
            }
            #expect(panel.preview.fullImage == nil)
        }
    }
}

extension QuickPanelTests {
    @Test func imeAndCharacterPickerOwnEscapeAndTabBeforeSearchAndPanelDismissal() {
        panel.open()
        panel.query = "needle"
        #expect(panel.handle(.tab, hasMarkedText: true) == .passThrough)
        #expect(panel.filter == .all)
        panel.handle(.backTab)
        #expect(panel.filter == .pinned)
        for expected in [ClipFilter.all, .text, .images, .files, .pinned] {
            panel.handle(.tab)
            #expect(panel.filter == expected)
        }
        #expect(panel.handle(.escape, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.escape, characterPickerVisible: true) == .passThrough)
        #expect(panel.query == "needle")
        #expect(panel.handle(.escape) == .handled)
        #expect(panel.query.isEmpty)
        #expect(panel.filter == .pinned)
        #expect(panel.handle(.escape) == .dismiss)
        #expect(!panel.isVisible)
        #expect(panel.handle(.escape) == .passThrough)
        panel.open()
        #expect(panel.handle(.settings) == .openSettings)
        #expect(!panel.isVisible)
    }
}

extension QuickPanelTests {
    @Test func physicalSlotsClickAndCopyRespectCurrentResultsAndEditorSelection() {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.handle(.enter, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.commandEnter) == .passThrough)
        #expect(panel.handle(.enter) == .paste(ordinary[0], .original))
        #expect(panel.handle(.shiftEnter) == .paste(ordinary[0], .plainText))
        #expect(panel.handle(.click(pin)) == .paste(pin, .original))
        #expect(panel.handle(.copy(hasSelection: true)) == .passThrough)
        #expect(panel.handle(.copy(hasSelection: false)) == .paste(pin, .copyOnly))
        #expect(panel.handle(.slot(0, plainText: false)) == .handled)
        #expect(panel.handle(.slot(10, plainText: true)) == .handled)
        for number in 1 ... 9 {
            #expect(panel.handle(.slot(number, plainText: false)) == .paste(ordinary[number - 1], .original))
            #expect(panel.handle(.slot(number, plainText: true)) == .paste(ordinary[number - 1], .plainText))
        }
        panel.close()
        var preferences = AppPreferences()
        preferences.defaultPaste = .copyOnly
        panel.open(preferences: preferences)
        panel.apply(results, query: "", filter: .all)
        #expect(panel.handle(.commandEnter) == .paste(ordinary[0], .original, forcePaste: true))
        #expect(panel.handle(.enter) == .paste(ordinary[0], .original))
        panel.filter = .files
        #expect(panel.handle(.enter) == .handled)
        #expect(panel.handle(.click(pin)) == .handled)
    }
}

extension QuickPanelTests {
    @Test func deletionRechecksPinsBeforeLiveResultsCatchUp() async throws {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        let target = ordinary[0]
        try await store.setPinned(true, for: target)
        guard case let .delete(id, confirmed) = panel.handle(.delete) else {
            Issue.record("Expected a deletion request")
            return
        }
        try await panel.performDelete(id, confirmed: confirmed, store: store)
        #expect(try await store.load(target)?.clip.pinnedAt != nil)
        #expect(panel.pendingDeletion == target)
        guard case let .delete(selected, accepted) = panel.handle(.enter) else {
            Issue.record("Expected confirmation")
            return
        }
        try await panel.performDelete(selected, confirmed: accepted, store: store)
        #expect(try await store.load(target) == nil)
    }

    @Test func pinAndDeleteTrackOneClipThroughReorderingAndProtectPinnedClips() async throws {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        let target = ordinary[0]
        #expect(panel.handle(.delete) == .delete(target))
        #expect(panel.handle(.togglePin) == .setPinned(target, true))
        try await store.setPinned(true, for: target)
        try await panel.apply(store.searchPrefix(""), query: "", filter: .all)
        #expect(panel.handle(.delete) == .confirmDelete(target))
        #expect(panel.handle(.togglePin) == .setPinned(target, false))
        #expect(panel.rowAction(.delete, for: pin) == .confirmDelete(pin))
        #expect(panel.rowAction(.delete, for: UUID()) == .handled)
        panel.filter = .files
        #expect(panel.handle(.delete) == .handled)
        #expect(panel.handle(.togglePin) == .handled)
    }

    @Test func activeDeletionFollowsTheNeighborWhileEvictionClosesPreview() async throws {
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.down)
        panel.handle(.togglePreview)
        #expect(panel.handle(.delete) == .delete(ordinary[1]))
        try await store.save(fixture.capture(.plainText("incoming")))
        try await panel.performDelete(ordinary[1], confirmed: false, store: store)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == ordinary[2] && panel.preview.mode == .locked)
        try await store.delete(ordinary[2])
        try await panel.refresh(in: store)
        #expect(panel.preview.mode == .hidden)
        #expect(panel.selectedID == panel.slots.first && panel.navigationTarget == nil)
    }

    @Test func deletingClipsAdvancesToAdjacentNeighborIncludingLastAndPinnedItems() async throws {
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.down)
        panel.handle(.down)
        #expect(panel.selectedID == ordinary[2])

        // Consecutive middle deletions walk forward through adjacent neighbors instead of resetting to top.
        for index in [2, 3] {
            guard case let .delete(id, confirmed) = panel.handle(.delete) else {
                Issue.record("Expected delete effect")
                return
            }
            #expect(id == ordinary[index])
            try await panel.performDelete(id, confirmed: confirmed, store: store)
            try await panel.refresh(in: store)
            #expect(panel.selectedID == ordinary[index + 1])
            #expect(panel.navigationTarget == ordinary[index + 1])
        }

        // Deleting a middle item while a brand-new Clip arrives at the top still lands on the next neighbor.
        guard case let .delete(midID, midConfirmed) = panel.handle(.delete) else {
            Issue.record("Expected delete effect")
            return
        }
        #expect(midID == ordinary[4])
        try await store.save(fixture.capture(.plainText("concurrent arrival")))
        try await panel.refresh(in: store)
        #expect(panel.selectedID == ordinary[4])
        try await panel.performDelete(midID, confirmed: midConfirmed, store: store)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == ordinary[5])

        // Deleting the last item steps back to the new last item.
        panel.handle(.last)
        let lastID = try #require(ordinary.last)
        #expect(panel.selectedID == lastID)
        guard case let .delete(tailID, tailConfirmed) = panel.handle(.delete) else {
            Issue.record("Expected delete effect")
            return
        }
        try await panel.performDelete(tailID, confirmed: tailConfirmed, store: store)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == ordinary[ordinary.count - 2])

        // Confirming deletion of a pinned item advances to the next item below it.
        panel.handle(.first)
        #expect(panel.selectedID == pin)
        #expect(panel.handle(.delete) == .confirmDelete(pin))
        guard case let .delete(pinID, pinConfirmed) = panel.handle(.enter) else {
            Issue.record("Expected confirmed delete effect")
            return
        }
        #expect(pinID == pin && pinConfirmed)
        try await panel.performDelete(pinID, confirmed: pinConfirmed, store: store)
        try await panel.refresh(in: store)
        #expect(panel.selectedID == panel.hits.first?.id)

        // Deleting the only remaining item clears selection cleanly.
        try await store.clear(.all)
        let sole = try await store.save(fixture.capture(.plainText("sole clip"))).id
        try await panel.refresh(in: store)
        #expect(panel.selectedID == sole)
        guard case let .delete(soleID, soleConfirmed) = panel.handle(.delete) else {
            Issue.record("Expected delete effect")
            return
        }
        try await panel.performDelete(soleID, confirmed: soleConfirmed, store: store)
        try await panel.refresh(in: store)
        #expect(panel.hits.isEmpty && panel.selectedID == nil)
    }
}

extension QuickPanelTests {
    @Test func hotKeyNeedsRepeatedPressBeforeReleaseAndCancelsSafely() {
        #expect(panel.hotKeyDown() == .open)
        panel.apply(results, query: "", filter: .all)
        #expect(panel.modifiersReleased() == .handled)
        #expect(panel.isVisible)
        #expect(panel.hotKeyDown() == .dismiss)
        #expect(!panel.isVisible)
        panel.hotKeyDown()
        panel.apply(results, query: "", filter: .all)
        for _ in 1 ... 12 { panel.hotKeyDown() }
        #expect(panel.selectedID == ordinary[1])
        #expect(panel.modifiersReleased() == .paste(ordinary[1], .original, forcePaste: true))
        #expect(panel.modifiersReleased() == .handled)
        panel.close()
        for cancelWithEscape in [true, false] {
            panel.hotKeyDown()
            panel.apply(results, query: "", filter: .all)
            panel.hotKeyDown()
            if cancelWithEscape {
                #expect(panel.handle(.escape) == .dismiss)
            } else {
                panel.close()
            }
            #expect(panel.modifiersReleased() == .handled)
            #expect(!panel.isVisible)
        }
        var preferences = AppPreferences()
        preferences.holdToCycle = false
        panel.hotKeyDown(preferences: preferences)
        panel.apply(results, query: "", filter: .all)
        #expect(panel.hotKeyDown() == .dismiss)
        #expect(panel.modifiersReleased() == .handled)
    }
}

extension QuickPanelTests {
    @Test func spaceShortPressLocksAndEscapeClosesPreviewBeforeSearch() async throws {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.handle(.spaceDown, hasMarkedText: true) == .passThrough)
        #expect(panel.handle(.spaceDown) == .handled)
        fixture.clock.now.addTimeInterval(0.259)
        #expect(panel.handle(.spaceUp) == .handled)
        #expect(panel.preview.mode == .locked)
        panel.query = "match"
        try await panel.apply(store.searchPrefix("match"), query: "match", filter: .all)
        #expect(panel.handle(.spaceDown) == .passThrough)
        #expect(panel.handle(.escape, hasMarkedText: true) == .passThrough)
        #expect(panel.preview.mode == .locked)
        #expect(panel.handle(.escape) == .handled)
        #expect(panel.preview.mode == .hidden)
        #expect(panel.query == "match")
        #expect(panel.handle(.escape) == .handled)
        #expect(panel.query == "")
        #expect(panel.handle(.escape) == .dismiss)
    }
}

extension QuickPanelTests {
    @Test func holdingSpacePeeksAtThresholdAndScrollDoesNotChangeSelection() async {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.handle(.pageDown) == .passThrough)
        panel.handle(.spaceDown)
        #expect(scheduler.delay == 0.260)
        fixture.clock.now.addTimeInterval(0.259)
        panel.handle(.spaceDown)
        #expect(panel.preview.mode == .hidden)
        fixture.clock.now.addTimeInterval(0.001)
        await scheduler.timer?()
        #expect(panel.preview.mode == .peeking)
        #expect(panel.handle(.optionUp) == .scrollPreview(up: true))
        #expect(panel.handle(.pageUp) == .scrollPreview(up: true, page: true))
        #expect(panel.handle(.optionDown) == .scrollPreview(up: false))
        #expect(panel.handle(.pageDown) == .scrollPreview(up: false, page: true))
        #expect(panel.selectedID == ordinary[0])
        panel.handle(.spaceUp)
        #expect(panel.preview.mode == .hidden)
        panel.handle(.spaceDown)
        fixture.clock.now.addTimeInterval(0.260)
        panel.handle(.spaceUp)
        #expect(panel.preview.mode == .hidden)
        panel.handle(.spaceDown)
        let stale = scheduler.timer
        panel.close()
        await stale?()
        #expect(panel.preview.mode == .hidden)
        #expect(scheduler.timer == nil)
    }
}

extension QuickPanelTests {
    @Test func hoveringWaitsForDwellAndManualDismissalSuppressesUntilSelectionChanges() async {
        panel.open(pointer: .zero)
        panel.apply(results, query: "", filter: .all)
        panel.hover(pin, at: CGPoint(x: 5, y: 4))
        #expect(scheduler.delay == 0.340)
        #expect(panel.preview.mode == .hidden)
        let stale = scheduler.timer
        panel.leaveRow(pin)
        await stale?()
        #expect(panel.preview.mode == .hidden)
        panel.hover(pin, at: CGPoint(x: 12, y: 4))
        fixture.clock.now.addTimeInterval(0.340)
        await scheduler.timer?()
        #expect(panel.preview.mode == .hover)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        panel.hover(pin, at: CGPoint(x: 14, y: 4))
        await scheduler.timer?()
        #expect(panel.preview.mode == .hidden)
        panel.hover(ordinary[0], at: CGPoint(x: 14, y: 28))
        await scheduler.timer?()
        #expect(panel.preview.mode == .hover)
        panel.preferences.previewTrigger = .spaceOnly
        #expect(panel.preview.mode == .hidden)
        panel.hover(pin, at: CGPoint(x: 16, y: 4))
        #expect(scheduler.timer == nil)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        #expect(panel.preview.mode == .locked)
    }
}

extension QuickPanelTests {
    @Test func previewInteractionLocksHoverAndProtectsThePointerUntilItMovesAgain() async {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        panel.hover(pin, at: .zero)
        await scheduler.timer?()
        #expect(panel.preview.mode == .hover)
        let release = CGPoint(x: 10, y: 38)
        panel.preview.beginInteraction()
        panel.hover(ordinary[0], at: release)
        #expect(panel.selectedID == pin && panel.preview.mode == .locked)
        panel.endPreviewInteraction(at: release)
        panel.hover(ordinary[0], at: release)
        #expect(panel.selectedID == pin)
        panel.hover(ordinary[0], at: CGPoint(x: 14, y: 38))
        #expect(panel.selectedID == ordinary.first)
        panel.handle(.togglePreview)
        panel.handle(.spaceDown)
        await scheduler.timer?()
        panel.preview.beginInteraction()
        #expect(panel.preview.mode == .peeking)
        panel.handle(.spaceUp)
        #expect(panel.preview.mode == .hidden && !panel.preview.isInteracting)
        panel.handle(.spaceDown)
        let stale = scheduler.timer
        panel.handle(.togglePreview)
        await stale?()
        #expect(panel.preview.mode == .locked)
        #expect(panel.handle(.spaceUp) == .passThrough)
    }

    @Test func pointerAimProtectsBothPreviewSidesOnlyWhileMovingIntoTheTriangle() {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        let first = CGPoint(x: 200, y: 150)
        for sign in [-1.0, 1.0] {
            let frame = CGRect(x: sign < 0 ? -200 : 300, y: 0, width: 300, height: 300)
            panel.hover(ordinary[0], at: first)
            panel.hover(pin, at: CGPoint(x: 200 + sign * 50, y: 182), previewFrame: frame)
            #expect(panel.selectedID == ordinary[0])
            panel.hover(pin, at: CGPoint(x: 200 + sign * 51, y: 250), previewFrame: frame)
            #expect(panel.selectedID == pin)
            panel.hover(ordinary[0], at: first)
            fixture.clock.now.addTimeInterval(0.3)
            panel.hover(pin, at: CGPoint(x: 200 + sign * 50, y: 182), previewFrame: frame)
            #expect(panel.selectedID == pin)
        }
    }
}

extension QuickPanelTests {
    @Test func fullImageIsEvictedSynchronouslyOnSelectionEscapeAndClose() async throws {
        let captured = try fixture.image(width: 4, height: 4)
        let clip = try await store.save(captured)
        let bytes = try #require(captured.payload.components.first?.data)
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        panel.open()
        try await panel.apply(store.searchPrefix(""), query: "", filter: .all)
        panel.cacheFullImage(image, for: clip.id)
        #expect(panel.preview.fullImage == nil)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        panel.cacheFullImage(image, for: clip.id)
        #expect(panel.preview.fullImage === image)
        panel.handle(.down)
        panel.cacheFullImage(image, for: clip.id)
        #expect(panel.preview.fullImage == nil)
        panel.handle(.up)
        panel.cacheFullImage(image, for: clip.id)
        #expect(panel.preview.fullImage === image)
        panel.handle(.escape)
        #expect(panel.preview.fullImage == nil)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)
        panel.cacheFullImage(image, for: clip.id)
        panel.close()
        panel.cacheFullImage(image, for: clip.id)
        #expect(panel.preview.fullImage == nil)
        #expect(panel.preview.mode == .hidden)
    }
}

extension QuickPanelTests {
    @Test func cycleReleaseIsDisarmedByEscapeEvenWhenPreviewOrIMEConsumesTheKey() {
        for composing in [false, true] {
            panel.hotKeyDown()
            panel.apply(results, query: "", filter: .all)
            panel.hotKeyDown()
            panel.handle(.spaceDown)
            panel.handle(.spaceUp)
            panel.handle(.escape, hasMarkedText: composing)
            #expect(panel.modifiersReleased() == .handled)
            panel.close()
        }
        panel.hotKeyDown()
        panel.apply(results, query: "", filter: .all)
        panel.hotKeyDown()
        #expect(panel.modifiersReleased(characterPickerVisible: true) == .handled)
        panel.handle(.spaceDown)
        #expect(panel.handle(.spaceUp, hasMarkedText: true) == .passThrough)
        #expect(scheduler.timer == nil)
    }
}

extension QuickPanelTests {
    @Test func queryOrCompositionCancelsPendingOrVisiblePeekAndEmptyResultsRejectNavigation() async throws {
        panel.open()
        panel.apply(results, query: "", filter: .all)
        #expect(panel.handle(.spaceUp) == .passThrough)
        #expect(panel.handle(.spaceUp, hasMarkedText: true) == .passThrough)
        panel.handle(.spaceDown)
        let stale = scheduler.timer
        panel.query = "absent"
        await stale?()
        #expect(panel.preview.mode == .hidden)
        #expect(panel.handle(.spaceUp) == .passThrough)
        try await panel.apply(store.searchPrefix("absent"), query: "absent", filter: .all)
        panel.handle(.down)
        #expect(panel.selectedID == nil)
        panel.query = ""
        panel.apply(results, query: "", filter: .all)
        #expect(panel.rowAction(.enter, for: pin) == .passThrough)
        panel.handle(.spaceDown)
        await scheduler.timer?()
        #expect(panel.preview.mode == .peeking)
        #expect(panel.handle(.spaceUp, characterPickerVisible: true) == .passThrough)
        #expect(panel.preview.mode == .hidden)
    }
}

extension QuickPanelTests {
    @Test func pointerAimStartsAtHoverOpeningAndAllowsReversalsNearTheEdge() async {
        panel.open(pointer: .zero)
        panel.apply(results, query: "", filter: .all)
        let frame = CGRect(x: 300, y: 0, width: 348, height: 300)
        panel.hover(pin, at: CGPoint(x: 200, y: 150))
        fixture.clock.now.addTimeInterval(0.340)
        await scheduler.timer?()
        panel.hover(ordinary[0], at: CGPoint(x: 250, y: 180), previewFrame: frame)
        #expect(panel.selectedID == pin)
        panel.hover(ordinary[0], at: CGPoint(x: 220, y: 180), previewFrame: frame)
        #expect(panel.selectedID == ordinary[0])
        panel.hover(pin, at: CGPoint(x: frame.maxX, y: 80))
        panel.hover(ordinary[1], at: CGPoint(x: 250, y: 120), previewFrame: frame)
        #expect(panel.selectedID == ordinary[1])
    }
}
