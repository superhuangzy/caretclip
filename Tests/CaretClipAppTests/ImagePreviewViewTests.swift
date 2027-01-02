import AppKit
@testable import CaretClipApp
import CaretClipCore
import Testing

@MainActor
struct ImagePreviewViewTests {
    private let frame = CGRect(x: -20000, y: -20000, width: 348, height: 380)

    private func image(width: Int = 800, height: Int = 2400) throws -> CapturedClip {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let metadata = ImageMetadata(uti: "public.png", width: width, height: height, byteSize: Int64(data.count))
        return CapturedClip(payload: .image(data: data, metadata: metadata), source: .unknown, copiedAt: TestClock().now)
    }

    private func show(_ id: UUID, in preview: PreviewPanelController) async throws -> PreviewImageScrollView {
        preview.show(id, frame: frame)
        let deadline = ContinuousClock.now + .seconds(3)
        while preview.scrollView == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        preview.window.contentView?.layoutSubtreeIfNeeded()
        return try #require(preview.scrollView as? PreviewImageScrollView)
    }

    private func mouse(_ type: NSEvent.EventType, in window: NSWindow, at point: CGPoint, clicks: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                        clickCount: clicks, pressure: 1))
    }

    private func waitForPreview(_ panel: QuickPanelState, mode: PanelPreviewState.Mode) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while panel.preview.mode == .hidden, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(panel.preview.mode == mode)
    }

    @Test func allImageSurfacesAcceptTheFirstClickWithoutTakingFocusOrMovingThePanel() throws {
        let scroll = PreviewImageScrollView(frame: .zero)
        let document = try #require(scroll.documentView)
        for surface in [scroll, scroll.contentView, document] {
            #expect(surface.acceptsFirstMouse(for: nil))
            #expect(!surface.needsPanelToBecomeKey)
            #expect(!surface.mouseDownCanMoveWindow)
        }
        #expect(scroll.contentView.isFlipped && document.isFlipped)
        #expect(document.wantsUpdateLayer)
    }

    @Test func tallImageStartsAtTheTopAndReleasesItsTextureWhenClosed() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image())
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            app.panel.open()
            try await app.panel.refresh(in: app.store)
            app.panel.handle(.togglePreview)
            let scroll = try await show(clip.id, in: preview)
            let document = try #require(scroll.documentView)
            let layer = try #require(document.layer)
            let scale = preview.window.backingScaleFactor
            #expect(scroll.contentView.frame.height < frame.height - 58)
            #expect(scroll.contentView.bounds.minY == 0)
            #expect(abs(scroll.contentView.bounds.width - 800 / scale) < 1)
            #expect(document.frame.size == CGSize(width: 800 / scale, height: 2400 / scale))
            #expect(layer.contents as AnyObject? === app.panel.preview.fullImage)
            #expect(layer.contentsScale == scale)
            #expect(layer.contentsGravity == .resize)
            #expect(layer.minificationFilter == .trilinear && layer.magnificationFilter == .linear)
            #expect(layer.backgroundColor != nil && layer.borderWidth == 0.5)

            app.panel.handle(.escape)
            preview.hide()
            document.updateLayer()
            #expect(app.panel.preview.fullImage == nil)
            #expect(layer.contents == nil && scroll.documentView == nil)
            #expect(preview.window.contentView == nil && preview.scrollView == nil)
        }
    }

    @Test func zoomAndResizeKeepTheReadingPositionUntilTheClipChanges() async throws {
        try await AppServicesTests().withApp { app in
            let small = try await app.store.save(image(width: 60, height: 40))
            let tall = try await app.store.save(image())
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            let panel = app.panel
            panel.open()
            try await panel.refresh(in: app.store)
            panel.handle(.togglePreview)
            let scroll = try await show(tall.id, in: preview)
            let fit = scroll.magnification
            #expect(scroll.zoomDescription == L10n.string("panel.zoomLevel", scroll.zoomPercent, 100))
            let clip = scroll.contentView
            scroll.scrollPreview(up: false, page: true)
            #expect(abs(clip.bounds.minY - clip.bounds.height * 0.85) < 1)
            let center = clip.bounds.midY
            preview.onShortcut?(.resetZoom)
            #expect(scroll.magnification == 1)
            #expect(abs(clip.bounds.midY - center) < 1)
            preview.onShortcut?(.zoomIn)
            #expect(scroll.magnification == 1.25)
            let x = clip.bounds.minX
            scroll.scrollPreview(up: false, page: false)
            #expect(abs(clip.bounds.midY - center - 76.8) < 1)
            #expect(clip.bounds.minX == x)

            let reading = clip.bounds.midY
            var shorter = frame
            shorter.size.height = 300
            preview.show(tall.id, frame: shorter)
            preview.window.contentView?.layoutSubtreeIfNeeded()
            #expect(scroll.magnification == 1.25)
            #expect(abs(clip.bounds.midY - reading) < 1)
            preview.onShortcut?(.zoomOut)
            preview.onShortcut?(.resetZoom)
            #expect(scroll.magnification == fit)
            #expect(abs(clip.bounds.midY - reading) < 1)

            panel.handle(.down)
            let next = try await show(small.id, in: preview)
            #expect(scroll.documentView == nil)
            #expect(next.magnification == 1)
            let document = try #require(next.documentView)
            #expect(abs(next.contentView.bounds.midY - document.frame.midY) < 1)
            #expect(abs(next.contentView.bounds.midX - document.frame.midX) < 1)
            preview.onShortcut?(.resetZoom)
            #expect(next.magnification == 2)
        }
    }

    @Test func anUntouchedPhotoRefitsToTheActualContentHeight() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image(width: 800, height: 800))
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            app.panel.open()
            try await app.panel.refresh(in: app.store)
            app.panel.handle(.togglePreview)
            let scroll = try await show(clip.id, in: preview)
            for height: CGFloat in [300, 380] {
                var resized = frame
                resized.size.height = height
                preview.show(clip.id, frame: resized)
                preview.window.contentView?.layoutSubtreeIfNeeded()
                let document = try #require(scroll.documentView)
                let rect = scroll.convert(document.bounds, from: document)
                #expect(abs(rect.minY - 8) < 1)
                #expect(abs(scroll.bounds.maxY - rect.maxY - 8) < 1)
            }
        }
    }

    @Test func draggingOutOfAHoverPreviewLocksTheClipUntilThePointerMovesAfterRelease() async throws {
        try await AppServicesTests().withApp { app in
            let other = try await app.store.save(image(width: 60, height: 40))
            let clip = try await app.store.save(image())
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            let panel = app.panel
            panel.open()
            try await panel.refresh(in: app.store)
            panel.hover(clip.id, at: .zero)
            try await waitForPreview(panel, mode: .hover)
            let scroll = try await show(clip.id, in: preview)
            let document = try #require(scroll.documentView)
            let window = preview.window
            let release = CGPoint(x: -30, y: 250)
            let screen = window.convertPoint(toScreen: release)
            try document.mouseDown(with: mouse(.leftMouseDown, in: window, at: CGPoint(x: 140, y: 150)))
            #expect(panel.preview.isInteracting && panel.preview.mode == .locked)
            try document.mouseDragged(with: mouse(.leftMouseDragged, in: window, at: CGPoint(x: 90, y: 200)))
            try document.mouseDragged(with: mouse(.leftMouseDragged, in: window, at: release))
            panel.hover(other.id, at: screen)
            #expect(panel.selectedID == clip.id)
            #expect(abs(scroll.contentView.bounds.minY * scroll.magnification - 100) < 1)
            try document.mouseUp(with: mouse(.leftMouseUp, in: window, at: release))
            #expect(!panel.preview.isInteracting)
            panel.hover(other.id, at: screen)
            #expect(panel.selectedID == clip.id)
            panel.hover(other.id, at: CGPoint(x: screen.x + 2, y: screen.y))
            #expect(panel.selectedID == other.id)
        }
    }

    @Test func markedTextSuppressesToolbarDoubleClickAndCommandScrollZoom() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image())
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            app.panel.open()
            try await app.panel.refresh(in: app.store)
            app.panel.handle(.togglePreview)
            let scroll = try await show(clip.id, in: controller.preview)
            let window = PanelWindow()
            window.contentView = controller.input.makeField()
            controller.input.focus()
            let editor = try #require(controller.input.editor)
            editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            try #require(editor.hasMarkedText())
            let fit = scroll.magnification
            scroll.zoom(.zoomIn)
            #expect(scroll.magnification == fit)
            try scroll.mouseDown(with: mouse(.leftMouseDown, in: controller.preview.window, at: .zero, clicks: 2))
            #expect(scroll.magnification == fit)
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 30, wheel2: 0, wheel3: 0))
            wheel.flags = .maskCommand
            try scroll.scrollWheel(with: #require(NSEvent(cgEvent: wheel)))
            #expect(scroll.magnification == fit && !app.panel.preview.isInteracting)
            editor.unmarkText()
            scroll.zoom(.zoomIn)
            #expect(scroll.magnification > fit)
        }
    }

    @Test func doubleClickKeepsThePointUnderTheCursorInBothDirections() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image())
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            app.panel.open()
            try await app.panel.refresh(in: app.store)
            app.panel.handle(.togglePreview)
            let scroll = try await show(clip.id, in: preview)
            scroll.scrollPreview(up: false, page: true)
            let document = try #require(scroll.documentView)
            let pointer = CGPoint(x: 46, y: 100)
            let original = document.convert(pointer, from: nil)
            let fit = scroll.magnification
            for expected in [1, fit] {
                try document.mouseDown(with: mouse(.leftMouseDown, in: preview.window, at: pointer, clicks: 2))
                try document.mouseUp(with: mouse(.leftMouseUp, in: preview.window, at: pointer, clicks: 2))
                let point = document.convert(pointer, from: nil)
                #expect(scroll.magnification == expected)
                #expect(abs(point.x - original.x) < 1 && abs(point.y - original.y) < 1)
                #expect(!app.panel.preview.isInteracting)
            }
        }
    }

    @Test func sourceMenuCancelsBothPendingAndActiveSpacePeeksButKeepsLockedPreviews() async throws {
        try await AppServicesTests().withApp { app in
            try await app.store.save(image())
            let panel = app.panel
            let input = QuickPanelInput(panel: panel, keyboard: app.keyboard)
            panel.open()
            try await panel.refresh(in: app.store)
            for wait in [false, true] {
                panel.handle(.spaceDown)
                if wait { try await waitForPreview(panel, mode: .peeking) }
                _ = input.sourceMenu([])
                #expect(panel.preview.mode == .hidden)
                #expect(panel.handle(.spaceUp) == .passThrough)
            }
            panel.handle(.togglePreview)
            _ = input.sourceMenu([])
            #expect(panel.preview.mode == .locked)
        }
    }

    @Test func commandScrollIgnoresMomentumAndKeepsTheSpacePeekTemporary() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image())
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            let panel = app.panel
            panel.open()
            try await panel.refresh(in: app.store)
            panel.handle(.spaceDown)
            try await waitForPreview(panel, mode: .peeking)
            let scroll = try await show(clip.id, in: preview)
            let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 30, wheel2: 0, wheel3: 0))
            wheel.flags = .maskCommand
            wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(CGScrollPhase.began.rawValue))
            let fit = scroll.magnification
            try scroll.scrollWheel(with: #require(NSEvent(cgEvent: wheel)))
            let zoomed = scroll.magnification
            #expect(zoomed > fit && panel.preview.isInteracting)
            wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(CGScrollPhase.cancelled.rawValue))
            try scroll.scrollWheel(with: #require(NSEvent(cgEvent: wheel)))
            #expect(!panel.preview.isInteracting)
            wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: 0)
            wheel.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(CGMomentumScrollPhase.begin.rawValue))
            let momentum = try #require(NSEvent(cgEvent: wheel))
            try #require(!momentum.momentumPhase.isEmpty && momentum.scrollingDeltaY != 0)
            scroll.scrollWheel(with: momentum)
            #expect(scroll.magnification == zoomed && panel.preview.mode == .peeking)
            panel.handle(.spaceUp)
            #expect(panel.preview.mode == .hidden)
        }
    }

    @Test func keyboardScrollingLocksAHoverPreviewAndAllowsFurtherSelection() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image())
            let controller = QuickPanelController(app: app)
            defer { controller.dismiss() }
            let panel = app.panel
            panel.open()
            try await panel.refresh(in: app.store)
            panel.hover(clip.id, at: .zero)
            try await waitForPreview(panel, mode: .hover)
            let scroll = try await show(clip.id, in: controller.preview)
            #expect(controller.input.send(.optionDown))
            #expect(abs(scroll.contentView.bounds.minY * scroll.magnification - 96) < 1)
            #expect(panel.preview.mode == .locked && !panel.preview.isInteracting)
        }
    }

    @Test func zoomButtonAnnouncesTheRealDetailTargetAndShowsTheCurrentPercentage() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image(width: 80, height: 40))
            let preview = PreviewPanelController(app: app)
            defer { preview.hide() }
            app.panel.open()
            try await app.panel.refresh(in: app.store)
            app.panel.handle(.togglePreview)
            let scroll = try await show(clip.id, in: preview)
            #expect(scroll.zoomDescription.contains("100%") && scroll.zoomDescription.contains("200%"))
            preview.onShortcut?(.zoomIn)
            #expect(scroll.zoomDescription.contains("125%"))
            for _ in 0 ..< 8 { preview.onShortcut?(.zoomIn) }
            #expect(scroll.zoomDescription.contains("400%"))
            let layer = try #require(scroll.documentView?.layer)
            #expect(layer.contents as AnyObject? === app.panel.preview.fullImage)
            #expect(layer.contentsScale == preview.window.backingScaleFactor)
        }
    }

    @Test func hidingTheSideWindowDuringADragDiscardsTheImageAndAnyLateCommands() async throws {
        try await AppServicesTests().withApp { app in
            let clip = try await app.store.save(image())
            let preview = PreviewPanelController(app: app)
            app.panel.open()
            try await app.panel.refresh(in: app.store)
            app.panel.handle(.togglePreview)
            let scroll = try await show(clip.id, in: preview)
            let late = preview.onShortcut
            let document = try #require(scroll.documentView)
            try document.mouseDown(with: mouse(.leftMouseDown, in: preview.window, at: CGPoint(x: 120, y: 120)))
            try #require(app.panel.preview.isInteracting)
            preview.hide()
            late?(.zoomIn)
            document.updateLayer()
            #expect(!app.panel.preview.isInteracting && app.panel.preview.fullImage == nil)
            #expect(document.layer?.contents == nil && preview.window.contentView == nil)
        }
    }
}
