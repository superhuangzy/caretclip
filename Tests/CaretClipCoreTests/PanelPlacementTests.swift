import CaretClipCore
import Foundation
import Testing

@MainActor
final class FakeAccessibility: AccessibilityProbe {
    var axTrusted = true
    var postEventAccess = false
    var isSecureEventInputEnabled = false
    var element = AccessibilityFocus()
    var focusReads = 0

    func focusedElement() async -> AccessibilityFocus {
        focusReads += 1
        return element
    }

    func requestAccess() { Issue.record("Unexpected permission prompt") }
    func resetAccessibility(bundleID _: String) async throws { Issue.record("Unexpected permission reset") }
}

@MainActor
struct PanelPlacementTests {
    let probe = FakeAccessibility()
    let primary = PanelScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                              visibleFrame: CGRect(x: 0, y: 40, width: 1440, height: 836))
    let left = PanelScreen(frame: CGRect(x: -1200, y: -180, width: 1200, height: 1080),
                           visibleFrame: CGRect(x: -1200, y: -180, width: 1200, height: 1056))
    let size = CGSize(width: 340, height: 350)

    @Test func zeroWidthCaretUsesZeroScreenHeightAndLowerPlacementLocksTopEdge() async throws {
        probe.element = AccessibilityFocus(caret: CGRect(x: -600, y: 300, width: 0, height: 20),
                                           control: CGRect(x: 20, y: 20, width: 120, height: 50))
        let placement = await PanelPlacement.resolve(strategy: .caretFirst, probe: probe, screens: [left, primary],
                                                     pointer: CGPoint(x: 40, y: 40), size: size)
        var panel = try #require(placement)
        #expect(panel.anchor == .caret(CGRect(x: -600, y: 580, width: 0, height: 20)))
        #expect(panel.frame == CGRect(x: -600, y: 224, width: 340, height: 350))
        panel.resize(height: 100)
        #expect(panel.frame == CGRect(x: -600, y: 474, width: 340, height: 100))
        panel.resize(height: 350)
        #expect(panel.frame.maxY == 574)
    }
}

extension PanelPlacementTests {
    @Test func bottomCompactControlFlipsClampsInsideSecondaryScreenAndLocksBottomEdge() async throws {
        probe.element.control = CGRect(x: -120, y: 980, width: 100, height: 80)
        let result = await PanelPlacement.resolve(strategy: .caretFirst, probe: probe, screens: [primary, left],
                                                  pointer: nil, size: size)
        var panel = try #require(result)
        #expect(panel.anchor == .compactControl(CGRect(x: -120, y: -160, width: 100, height: 80)))
        #expect(panel.frame == CGRect(x: -348, y: -74, width: 340, height: 350))
        panel.resize(height: 180)
        #expect(panel.frame.minY == -74)
        panel.resize(height: 1400)
        #expect(panel.frame.maxY <= 868)
        #expect(panel.frame.minY >= -172)
    }
}

extension PanelPlacementTests {
    @Test func inaccessibleSecureOrOversizedTargetsFallBackToPointer() async {
        let pointer = CGPoint(x: 1, y: 870)
        func resolve() async -> PanelPlacement? {
            await PanelPlacement.resolve(strategy: .caretFirst, probe: probe, screens: [primary], pointer: pointer, size: size)
        }
        probe.element = AccessibilityFocus(caret: CGRect(x: 30, y: 60, width: 0, height: 17),
                                           control: CGRect(x: 4, y: 60, width: 100, height: 20))
        probe.axTrusted = false
        #expect(await resolve()?.anchor == .pointer(pointer))
        probe.axTrusted = true
        probe.isSecureEventInputEnabled = true
        #expect(await resolve()?.anchor == .pointer(pointer))
        #expect(probe.focusReads == 0)
        probe.isSecureEventInputEnabled = false
        probe.element.isSecure = true
        #expect(await resolve()?.anchor == .pointer(pointer))
        probe.element = AccessibilityFocus(caret: CGRect(x: -900, y: 0, width: 0, height: 10),
                                           control: CGRect(x: 4, y: 60, width: 500, height: 81))
        let panel = await resolve()
        #expect(panel?.anchor == .pointer(pointer))
        #expect(panel?.frame == CGRect(x: 8, y: 514, width: 340, height: 350))
        #expect(probe.focusReads == 2)
    }
}

extension PanelPlacementTests {
    @Test func preferencesBypassAXAndMissingPointerCentersOnWindowOrVisibleScreen() async {
        let window = CGRect(x: 200, y: 220, width: 780, height: 420)
        let status = CGRect(x: 1390, y: 876, width: 22, height: 24)
        let pointer = CGPoint(x: -450, y: 500)
        func resolve(_ strategy: PlacementStrategy, _ mouse: CGPoint? = nil, _ window: CGRect? = nil) async -> PanelPlacement? {
            await PanelPlacement.resolve(strategy: strategy, probe: probe, screens: [primary, left], pointer: mouse,
                                         size: size, activeWindow: window, statusItem: status)
        }
        #expect(await resolve(.pointer, pointer)?.anchor == .pointer(pointer))
        let centered = await resolve(.screenCenter, pointer, window)
        #expect(centered?.anchor == .center(left.visibleFrame))
        #expect(centered?.frame == CGRect(x: -770, y: 173, width: 340, height: 350))
        let menu = await resolve(.statusItem, pointer)
        #expect(menu?.anchor == .statusItem(status))
        #expect(menu?.frame == CGRect(x: 1092, y: 518, width: 340, height: 350))
        #expect(probe.focusReads == 0)
        let fallback = await resolve(.caretFirst, CGPoint(x: 2000, y: 0), window)
        #expect(fallback?.anchor == .center(window))
        #expect(fallback?.frame == CGRect(x: 420, y: 255, width: 340, height: 350))
        #expect(await resolve(.caretFirst)?.anchor == .center(primary.visibleFrame))
        #expect(await PanelPlacement.resolve(strategy: .pointer, probe: probe, screens: [], pointer: nil, size: size) == nil)
    }
}

extension PanelPlacementTests {
    @Test(arguments: [900.0, 1024.0, 1280.0])
    func centeredPreviewFitsTheAvailableSideWithoutOverlap(width: CGFloat) {
        let frame = CGRect(x: -width, y: 0, width: width, height: 720)
        let screen = PanelScreen(frame: frame, visibleFrame: frame)
        let panel = PanelPlacement(anchor: .center(frame), screen: screen, size: size)
        let preview = panel.previewFrame(size: CGSize(width: 348, height: 410))
        #expect(frame.insetBy(dx: 8, dy: 8).contains(preview))
        #expect(preview.width == min(348, (width - size.width) / 2 - 16))
        #expect(!panel.frame.intersects(preview))
    }

    @Test func previewUsesVerticalSpaceWhenThePanelFillsTheWidth() {
        let frame = CGRect(x: 0, y: 0, width: 350, height: 800)
        let screen = PanelScreen(frame: frame, visibleFrame: frame)
        let panel = PanelPlacement(anchor: .center(frame), screen: screen, size: size)
        let preview = panel.previewFrame(size: CGSize(width: 348, height: 410))
        #expect(frame.insetBy(dx: 8, dy: 8).contains(preview))
        #expect(!preview.isEmpty)
        #expect(!panel.frame.intersects(preview))
    }

    @Test func sidePreviewPrefersRightFlipsLeftAndClampsVertically() {
        let right = PanelPlacement(anchor: .pointer(CGPoint(x: 30, y: 70)), screen: primary, size: size)
        let previewSize = CGSize(width: 348, height: 410)
        #expect(right.previewFrame(size: previewSize) == CGRect(x: 378, y: 48, width: 348, height: 410))
        let flipped = PanelPlacement(anchor: .pointer(CGPoint(x: -24, y: 700)), screen: left, size: size)
        #expect(flipped.previewFrame(size: previewSize) == CGRect(x: -704, y: 284, width: 348, height: 410))
    }
}
