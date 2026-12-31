import AppKit
@testable import CaretClipApp
import Testing

@MainActor
@Test func statusIconsDescribeCaptureState() throws {
    let chinese = Bundle.module.preferredLocalizations.first?.lowercased() == "zh-hans"
    let descriptions: [(StatusIcon, String, String)] = [
        (.active, "CaretClip", "CaretClip"),
        (.paused, "CaretClip (Capture Paused)", "CaretClip（已暂停记录）"),
        (.ignoreNextCopy, "CaretClip (Ignoring Next Copy)", "CaretClip（将忽略下一次复制）"),
        (.accessDenied, "CaretClip (Clipboard Access Denied)", "CaretClip（剪贴板访问被拒绝）"),
    ]
    for (icon, english, translated) in descriptions {
        let image = try #require(icon.image)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
        #expect(image.accessibilityDescription == (chinese ? translated : english))
        let bitmaps = image.representations.compactMap { $0 as? NSBitmapImageRep }
        #expect(Set(bitmaps.map(\.pixelsWide)) == [18, 36])
        #expect(image.representations.count > bitmaps.count)
    }
}
