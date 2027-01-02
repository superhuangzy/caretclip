import CaretClipCore
import Foundation
import Testing

@Test func resizingRefitsUntilTheFirstPanThenPreservesThePixelAtTheCenter() throws {
    let square = CGSize(width: 300, height: 300)
    let taller = CGSize(width: 300, height: 400)
    var view = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: 1200, height: 12000), viewport: square, backingScale: 2))
    view.resize(viewport: taller, backingScale: 1)
    #expect(view.scale == 0.25)
    #expect(view.origin == .zero)
    view.scroll(to: CGPoint(x: 0, y: 3200))
    view.resize(viewport: square, backingScale: 2)
    #expect(view.scale == 0.25)
    #expect(view.origin == CGPoint(x: -300, y: 1400))
    view.zoom(to: 1)
    view.scroll(to: CGPoint(x: 200, y: 3000))
    view.resize(viewport: taller, backingScale: 1)
    #expect(view.scale == 1)
    #expect(view.origin == CGPoint(x: 550, y: 6100))

    var photo = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: 800, height: 800),
                                                  viewport: CGSize(width: 216, height: 216), backingScale: 1))
    photo.zoom(to: 0.3)
    photo.resize(viewport: CGSize(width: 416, height: 416), backingScale: 1)
    #expect(photo.scale == 0.5)
    #expect(photo.origin == CGPoint(x: -16, y: -16))
}

@Test func togglingAtOrNearFullSizeShowsDoubleSizeThenRestoresFit() throws {
    for width in [276, 300] {
        var view = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: width, height: 150),
                                                     viewport: CGSize(width: 292, height: 220), backingScale: 1))
        let fit = view.scale
        view.toggle()
        #expect(view.scale == 2)
        view.toggle()
        #expect(view.scale == fit)
    }
}

@Test func stepZoomSnapsInBothDirectionsAndCanLeaveEachStop() throws {
    var view = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: 1200, height: 12000),
                                                 viewport: CGSize(width: 300, height: 300), backingScale: 2))
    for expected: CGFloat in [0.625, 0.78125, 1, 1.25] {
        view.step(zoomIn: true)
        #expect(view.scale == expected)
    }
    view.zoom(to: 1.12)
    view.step(zoomIn: false)
    #expect(view.scale == 1)
    view.step(zoomIn: false)
    #expect(view.scale == 0.8)
    view.zoom(to: 0.55)
    view.step(zoomIn: false)
    #expect(view.scale == 0.5)
    view.step(zoomIn: false)
    #expect(view.scale == 0.4)
    view.zoom(to: 0.37)
    view.step(zoomIn: true)
    #expect(view.scale == 0.5)
}

@Test func togglingZoomKeepsTheReadingPositionUnderTheCenterOrPointer() throws {
    var view = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: 1200, height: 12000),
                                                 viewport: CGSize(width: 300, height: 300), backingScale: 2))
    view.scroll(to: CGPoint(x: 0, y: 2000))
    view.toggle()
    #expect(view.scale == 1)
    #expect(view.origin == CGPoint(x: 150, y: 2150))
    view.toggle()
    #expect(view.scale == 0.5)
    #expect(view.origin == CGPoint(x: 0, y: 2000))

    let pointer = CGPoint(x: 60, y: 100)
    view.toggle(around: pointer)
    #expect(view.origin == CGPoint(x: 60, y: 2100))
    view.zoom(to: 5, around: pointer)
    #expect(view.scale == 4)
    #expect(view.origin == CGPoint(x: 105, y: 2175))
    view.scroll(to: CGPoint(x: 900, y: 8000))
    #expect(view.origin == CGPoint(x: 525, y: 5925))
    view.zoom(to: 0)
    #expect(view.scale == view.minimumScale)
    view.toggle()
    #expect(view.scale == 0.5)
    #expect(abs(view.origin.y - 2700) < 0.001)
}

@Test func topAlignedFitRequiresExceedingBothTallImageThresholds() throws {
    func preview(_ width: Int, _ height: Int, viewportHeight: Int = 400) throws -> ImagePreviewGeometry {
        try #require(ImagePreviewGeometry(pixelSize: CGSize(width: width, height: height),
                                          viewport: CGSize(width: 360, height: viewportHeight), backingScale: 2))
    }

    let screenshot = try preview(1200, 12000)
    #expect(screenshot.scale == 0.6)
    #expect(screenshot.minimumScale == 0.064)
    #expect(screenshot.origin == .zero)
    #expect(try preview(900, 1600).scale == 0.8)
    #expect(try preview(900, 1200).scale == 0.64)
    #expect(try preview(1000, 1600).scale == 0.48)
    #expect(try preview(1000, 1601).scale == 0.72)
    #expect(try preview(900, 1600, viewportHeight: 512).scale == 0.62)
    #expect(try preview(900, 1600, viewportHeight: 511).scale == 0.8)
    let narrow = try preview(400, 1200)
    #expect(narrow.scale == 1)
    #expect(narrow.origin == CGPoint(x: -80, y: 0))
}

@Test func imagePreviewFitsAtOnePhysicalPixelOrSmaller() throws {
    let viewport = CGSize(width: 336, height: 256)
    let screenshot = CGSize(width: 640, height: 320)
    #expect(ImagePreviewGeometry(pixelSize: screenshot, viewport: .zero, backingScale: 2) == nil)
    #expect(ImagePreviewGeometry(pixelSize: screenshot, viewport: viewport, backingScale: 0) == nil)

    let standard = try #require(ImagePreviewGeometry(pixelSize: screenshot, viewport: viewport, backingScale: 1))
    #expect(standard.documentSize == screenshot)
    #expect(standard.scale == 0.5)
    #expect(standard.origin == CGPoint(x: -16, y: -96))
    let retina = try #require(ImagePreviewGeometry(pixelSize: screenshot, viewport: viewport, backingScale: 2))
    #expect(retina.documentSize == CGSize(width: 320, height: 160))
    #expect(retina.scale == 1)
    #expect(retina.origin == CGPoint(x: -8, y: -48))

    let tiny = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: 80, height: 40), viewport: viewport, backingScale: 2))
    #expect(tiny.scale == 1)
    #expect(tiny.minimumScale == 1)
    #expect(tiny.origin == CGPoint(x: -148, y: -118))
    let panorama = try #require(ImagePreviewGeometry(pixelSize: CGSize(width: 3200, height: 200), viewport: viewport, backingScale: 1))
    #expect(panorama.scale == 0.1)
    #expect(panorama.origin == CGPoint(x: -80, y: -1180))
}
