import CaretClipCore
import Foundation
import ImageIO

struct Corpus: CaretClipCore.Clock {
    static let seed: UInt64 = 0xCAFE_C11F
    let now = Date(timeIntervalSince1970: 1_750_000_000)

    struct FirefoxHits {
        static let source = ClipSource.application(bundleID: "org.example.app0", displayName: "Firefox")
        var all: Set<UUID> = []
        var bank: Set<UUID> = []
        var deep: Set<UUID> = []
    }

    @discardableResult
    static func populate(_ store: ClipStore, scale: Scale) async throws -> FirefoxHits {
        var expected = FirefoxHits()
        for index in 0 ..< scale.count {
            let capture = try autoreleasepool { try Self.clip(index) }
            try await store.save(capture)
            let clip = capture.clip
            guard clip.source == FirefoxHits.source else { continue }
            expected.all.insert(clip.id)
            if clip.previewTitle.contains("招商银行") { expected.bank.insert(clip.id) }
            if index % 1000 == 1 { expected.deep.insert(clip.id) }
        }
        return expected
    }

    static func clip(_ index: Int) throws -> CapturedClip {
        let random = Int(((seed + UInt64(index)) &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407) >> 32)
        // Reserve two Firefox samples and a matching Notes control in every thousand.
        let app = switch index % 1000 {
        case 1, 2: 0
        case 3: 1
        default: random / 100 % 4
        }
        let displayName = ["Firefox", "Notes", "Terminal", "编辑器"][app]
        let unknown = index % 50 == 49
        let copied = Corpus().now.addingTimeInterval(Double(index - 50000) * 60)
        let id = UUID(uuid: (0, 0, 0, 0, 0, 0, 64, 0, 128, 0, 0, 0, 0, 0, UInt8(index >> 8), UInt8(index % 256)))
        var capture = try CapturedClip(
            payload: payload(index, source: unknown ? "" : displayName, random: random),
            source: unknown ? .unknown : .application(bundleID: "org.example.app\(app)", displayName: displayName),
            copiedAt: copied, id: id
        )
        capture.clip.pasteCount = random / 400 % 5
        if random % 197 == 0 { capture.clip.pinnedAt = copied }
        return capture
    }

    private static func payload(_ index: Int, source: String, random: Int) throws -> ClipPayload {
        // Every thousand contains deep, verifiable FTS hits outside both title and search prefix.
        let offset = index % 1000
        if offset == 2 { return .plainText("招商银行 账单 \(index)") }
        let kind = switch offset {
        case 0: 0
        case 1, 3: 4
        default: random % 100
        }
        switch kind {
        case 0 ..< 4:
            return .fileList((0 ..< (offset == 0 ? 1000 : 3)).map { file in
                let name = "chapter-\(file).txt"
                let path = "/Project/\(index)/\(file == 999 ? "归档原件" : "Drafts")/\(name)"
                return FileSnapshot(path: path, displayName: name, isDirectory: false, utTypeIdentifier: "public.plain-text")
            })
        case 4 ..< 9:
            let text = String(repeating: "Reading cache and retrying the request from the previous session.\n", count: 12)
            let suffix = switch offset {
            case 1: "离线校验"
            case 3: "离线校对"
            default: "done"
            }
            return .plainText("\(text)\(source) \(suffix) \(index)")
        case 9:
            return try png(width: 96 + index % 480, height: 80 + index / 480)
        case 10 ..< 20:
            let text = "行业报告 第 \(index) 期"
            return .richText(plainText: text, rtf: nil, html: Data("<strong>\(text)</strong>".utf8))
        default:
            let snippets = [
                "git checkout -b feature/issue-", "https://example.org/news/", "SELECT name FROM files WHERE id = ",
                "Open recent project ", "let maximumRetryCount = ", "从头重新开始 ", "招商银行 账单 ",
                "重庆火锅 订单 ", "音乐播放列表 ", "项目代码 review ",
            ]
            return .plainText(snippets[random / 400 % snippets.count] + String(index))
        }
    }

    static func png(width: Int, height: Int, alpha: Bool = false) throws -> ClipPayload {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        for y in stride(from: 0, to: height, by: 24) {
            context.setFillColor(red: 0.1, green: CGFloat(y) / CGFloat(height), blue: 0.7, alpha: 1)
            context.fill(CGRect(x: 0, y: y, width: width - y % 80, height: 20))
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        let metadata = ImageMetadata(uti: "public.png", width: width, height: height, byteSize: Int64(data.length))
        return .image(data: data as Data, metadata: metadata)
    }
}
