import CaretClipCore
import Foundation
import ImageIO
import Testing

@Test func corruptOrOversizedSourcesAreUnavailable() async throws {
    let oversized = try encodedImage("public.png", width: 16385, height: 1)
    for bytes in [Data("corrupt".utf8), oversized] {
        await #expect(throws: CocoaError(.fileReadCorruptFile)) { try await PreviewImage.decode(bytes) }
    }
}

@Test func cancelledDecodeDiscardsTheTexture() async throws {
    let bytes = try encodedImage("public.png")
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await PreviewImage.decode(bytes)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test func previewDistinguishesAlphaFromSkipChannels() async throws {
    let transparent = try encodedImage("public.png", alpha: .premultipliedLast)
    let opaque = try encodedImage("public.png")
    #expect(try await PreviewImage.decode(transparent).hasAlpha)
    #expect(try await !PreviewImage.decode(opaque).hasAlpha)
}

@Test(arguments: [1, 6])
func hdrPreviewDecodesToSDRWithOrWithoutRotation(orientation: Int) async throws {
    let hdr = try #require(CGColorSpace(name: CGColorSpace.itur_2100_HLG))
    let bytes = try encodedImage("public.png", orientation: orientation, space: hdr)
    let preview = try await PreviewImage.decode(bytes)
    let space = try #require(preview.cgImage.colorSpace)
    #expect(!CGColorSpaceUsesITUR_2100TF(space))
    #expect(preview.cgImage.bitsPerComponent == 8)
}

@Test func largePreviewLimitsOnlyTheTextureTo36MillionPixels() async throws {
    let bytes = try encodedImage("public.png", width: 7000, height: 7000)
    let preview = try await PreviewImage.decode(bytes)
    #expect(preview.originalPixelSize == CGSize(width: 7000, height: 7000))
    #expect(preview.cgImage.width == 6000)
    #expect(preview.cgImage.height == 6000)
}

@Test func rotatedPreviewAccountsForRoundingOnTheShortSide() async throws {
    let bytes = try encodedImage("public.jpeg", width: 8000, height: 4574, orientation: 6)
    let preview = try await PreviewImage.decode(bytes)
    #expect(preview.originalPixelSize == CGSize(width: 4574, height: 8000))
    #expect(preview.cgImage.height > 7900)
    #expect(preview.cgImage.width * preview.cgImage.height <= 36_000_000)
}

extension QuickPanelTests {
    @Test func aLateLoadCannotRepopulateTheSameClipAfterReselectOrReopen() async throws {
        let clip = try await store.save(fixture.image())
        let matches = try await store.searchPrefix("")
        enum Reset: CaseIterable { case reselect, preview, panel }
        for reset in Reset.allCases {
            panel.open()
            panel.apply(matches, query: "", filter: .all)
            panel.handle(.spaceDown)
            panel.handle(.spaceUp)
            // Run the transition at loadPreview's first suspension on the main actor.
            let transition = Task { @MainActor in
                switch reset {
                case .reselect:
                    panel.handle(.down)
                    panel.handle(.up)
                    return
                case .preview:
                    panel.handle(.escape)
                case .panel:
                    panel.close()
                    panel.open()
                    panel.apply(matches, query: "", filter: .all)
                }
                panel.handle(.spaceDown)
                panel.handle(.spaceUp)
            }
            let result = try await panel.loadPreview(in: store)
            await transition.value
            #expect(panel.selectedID == clip.id)
            #expect(panel.preview.mode == .locked)
            #expect(result == nil)
            #expect(panel.preview.fullImage == nil)
            panel.close()
        }
    }

    @Test func tallScreenshotLoadsEveryPixelFromTheOriginal() async throws {
        let captured = try fixture.image(width: 1200, height: 12000)
        try await store.save(captured)
        panel.open()
        try await panel.refresh(in: store)
        panel.handle(.spaceDown)
        panel.handle(.spaceUp)

        let loaded = try await panel.loadPreview(in: store)
        #expect(loaded?.payload == captured.payload)
        #expect(panel.preview.fullImage?.width == 1200)
        #expect(panel.preview.fullImage?.height == 12000)
    }
}
