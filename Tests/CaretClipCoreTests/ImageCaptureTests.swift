import CaretClipCore
import Foundation
import ImageIO
import Testing

func encodedImage(_ type: String, width: Int = 32, height: Int = 32, orientation: Int = 1, depth: Int = 8,
                  space: CGColorSpace = CGColorSpaceCreateDeviceRGB(), alpha: CGImageAlphaInfo = .noneSkipLast) throws -> Data
{
    if type == "public.webp" || type == "public.heic" {
        let name = type == "public.webp" ? "pixel.webp" : "square.heic"
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures/\(name)")
        return try Data(contentsOf: url)
    }
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: depth, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue | (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
    ))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
}

@Test func imagePreservesTheBestSingleOriginalAndSkipsText() async throws {
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    let types = ["public.png", "public.heic", "public.jpeg", "public.webp"]
    var representations = ["public.tiff": Data(), "public.utf8-plain-text": Data("alt".utf8)]
    for type in types.reversed() {
        let bytes = try encodedImage(type)
        representations[type] = bytes
        board.copy([representations])
        let result = try #require(await pipeline.pollNow())
        #expect(result.clip.kind == .image)
        #expect(result.clip.imageMetadata?.uti == type)
        #expect(result.clip.imageMetadata?.width == (type == "public.webp" ? 1 : 32))
        #expect(result.clip.imageMetadata?.byteSize == Int64(bytes.count))
        #expect(result.payload.plainText.isEmpty)
        #expect(result.payload.components.map(\.role) == [.image])
        #expect(result.payload.components.first?.data == bytes)
        #expect(board.requested == ["items", type])
    }
}

@Test func tiffConvertsToSingleLosslessPNGAfterEmptyHTML() async throws {
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    let tiff = try encodedImage("public.tiff", width: 11, height: 7)
    board.copy([["public.tiff": tiff, "public.html": Data("<p><img src='local'></p>".utf8)]])
    let result = try #require(await pipeline.pollNow())
    let component = try #require(result.payload.components.first)
    #expect(component.uti == "public.png")
    #expect(result.clip.imageMetadata == ImageMetadata(uti: "public.png", width: 11, height: 7, byteSize: Int64(component.data.count)))
    let source = try #require(CGImageSourceCreateWithData(component.data as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == "public.png")
    #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 11)
}

@Test func imageLimitsIncludeExactBoundariesAndPrecedeTIFFDecode() async throws {
    let board = FakePasteboard()
    let pipeline = CapturePipeline(pasteboard: board, clock: FakeClock())
    var bytes = try encodedImage("public.png", width: 16384, height: 1)
    bytes.append(Data(repeating: 0, count: 30 * 1024 * 1024 - bytes.count))
    board.copy([["public.png": bytes]])
    #expect(await pipeline.pollNow()?.clip.totalPayloadBytes == 31_457_280)
    bytes.append(0)
    board.copy([["public.png": bytes, "public.utf8-plain-text": Data("other".utf8)]])
    let tooLarge = await pipeline.pollNow() == nil
    #expect(tooLarge)
    for type in ["public.png", "public.tiff"] {
        let data = try encodedImage(type, width: 1, height: 16385)
        board.copy([[type: data, "public.utf8-plain-text": Data("other".utf8)]])
        let tooTall = await pipeline.pollNow() == nil
        #expect(tooTall)
    }
}
