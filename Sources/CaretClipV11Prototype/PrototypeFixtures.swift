import AppKit
import CaretClipCore
import CoreGraphics
import Foundation
import ImageIO

// MARK: - In-Memory Realistic Fixtures (Zero SQLite / Zero Production Side Effects)

enum PrototypeFixtures {
    static func buildAll() -> [PrototypeClip] {
        let now = Date()
        var items: [PrototypeClip] = []

        func textClip(
            _ text: String,
            fullText: String? = nil,
            source: ClipSource,
            pinned: Bool = false,
            minutesAgo: Double,
            rtf: Data? = nil,
            html: Data? = nil
        ) -> PrototypeClip {
            let full = fullText ?? text
            let preview = String(text.prefix(256))
            let py = PrototypePinyin.index(preview)
            let srcName: String = switch source {
            case let .application(_, n): n
            case .unknown: ""
            }
            let srcPy = PrototypePinyin.index(srcName)
            let kind: ClipKind = (rtf != nil || html != nil) ? .richText : .plainText
            return PrototypeClip(
                id: UUID(),
                kind: kind,
                previewTitle: preview,
                fullPlainText: full,
                rtfData: rtf,
                htmlData: html,
                imagePNGData: nil,
                thumbnailImage: nil,
                imageMetadata: nil,
                hasAlpha: false,
                fileSnapshots: [],
                missingFileIndices: [],
                source: source,
                isPinned: pinned,
                totalBytes: Int64(full.utf8.count + (rtf?.count ?? 0) + (html?.count ?? 0)),
                lastActivityAt: now.addingTimeInterval(-minutesAgo * 60),
                pinyinFull: py.full,
                pinyinInitials: py.initials,
                sourcePinyinFull: srcPy.full,
                sourcePinyinInitials: srcPy.initials
            )
        }

        func imageClip(
            width: Int,
            height: Int,
            hasAlpha: Bool,
            source: ClipSource,
            pinned: Bool = false,
            minutesAgo: Double,
            draw: (CGContext, CGSize) -> Void
        ) -> PrototypeClip {
            let png = renderPNG(width: width, height: height, hasAlpha: hasAlpha, draw: draw)
            let thumb = downsampleThumbnail(png, maxPixel: 320)
            let srcName: String = switch source {
            case let .application(_, n): n
            case .unknown: ""
            }
            let srcPy = PrototypePinyin.index(srcName)
            let meta = ImageMetadata(uti: "public.png", width: width, height: height, byteSize: Int64(png.count))
            return PrototypeClip(
                id: UUID(),
                kind: .image,
                previewTitle: "PNG  \(width) × \(height)",
                fullPlainText: "",
                rtfData: nil,
                htmlData: nil,
                imagePNGData: png,
                thumbnailImage: thumb,
                imageMetadata: meta,
                hasAlpha: hasAlpha,
                fileSnapshots: [],
                missingFileIndices: [],
                source: source,
                isPinned: pinned,
                totalBytes: Int64(png.count),
                lastActivityAt: now.addingTimeInterval(-minutesAgo * 60),
                pinyinFull: "",
                pinyinInitials: "",
                sourcePinyinFull: srcPy.full,
                sourcePinyinInitials: srcPy.initials
            )
        }

        func fileClip(
            _ files: [FileSnapshot],
            missing: IndexSet = [],
            source: ClipSource,
            pinned: Bool = false,
            minutesAgo: Double
        ) -> PrototypeClip {
            let preview = files.map(\.displayName).joined(separator: ", ")
            let py = PrototypePinyin.index(preview)
            let srcName: String = switch source {
            case let .application(_, n): n
            case .unknown: ""
            }
            let srcPy = PrototypePinyin.index(srcName)
            return PrototypeClip(
                id: UUID(),
                kind: .fileList,
                previewTitle: preview,
                fullPlainText: files.map(\.path).joined(separator: "\n"),
                rtfData: nil,
                htmlData: nil,
                imagePNGData: nil,
                thumbnailImage: nil,
                imageMetadata: nil,
                hasAlpha: false,
                fileSnapshots: files,
                missingFileIndices: missing,
                source: source,
                isPinned: pinned,
                totalBytes: Int64(files.count * 48_120),
                lastActivityAt: now.addingTimeInterval(-minutesAgo * 60),
                pinyinFull: py.full,
                pinyinInitials: py.initials,
                sourcePinyinFull: srcPy.full,
                sourcePinyinInitials: srcPy.initials
            )
        }

        let wechat = ClipSource.application(bundleID: "com.tencent.xinWeChat", displayName: "微信")
        let safari = ClipSource.application(bundleID: "com.apple.Safari", displayName: "Safari")
        let finder = ClipSource.application(bundleID: "com.apple.finder", displayName: "访达")
        let vscode = ClipSource.application(bundleID: "com.microsoft.VSCode", displayName: "Visual Studio Code")
        let chrome = ClipSource.application(bundleID: "com.google.Chrome", displayName: "Google Chrome")
        let previewApp = ClipSource.application(bundleID: "com.apple.Preview", displayName: "预览")
        let idea = ClipSource.application(bundleID: "com.jetbrains.intellij", displayName: "IntelliJ IDEA Ultimate")
        let lark = ClipSource.application(bundleID: "com.electron.lark", displayName: "飞书")
        let longCNApp = ClipSource.application(bundleID: "com.apple.systempreferences", displayName: "系统设置与网络诊断工具")

        // 1. Pinned PlainText (Pinyin zsyh / zhaoshang / polyphone 行)
        items.append(textClip(
            "招商银行企业网银打款账号：6214 8301 9920 1847（开户行：深圳高新园支行）",
            source: wechat,
            pinned: true,
            minutesAgo: 2
        ))

        // 2. Pinned Light-mode 16:9 Web Dashboard Screenshot (2560 × 1440)
        items.append(imageClip(width: 2560, height: 1440, hasAlpha: false, source: safari, pinned: true, minutesAgo: 4) { ctx, size in
            drawLightWebDashboard(ctx, size: size)
        })

        // 3. Pinned FileList (tests .path snippet + missing file triangle & strikethrough)
        items.append(fileClip([
            FileSnapshot(path: "/Users/huangzy/Workspace/caretclip/docs/specs/v1.1-spec.md", displayName: "v1.1-spec.md", isDirectory: false, utTypeIdentifier: "net.daringfireball.markdown"),
            FileSnapshot(path: "/Users/huangzy/Finance/2026-Q4/archive/2026-Q4-invoice.pdf", displayName: "2026-Q4-invoice.pdf", isDirectory: false, utTypeIdentifier: "com.adobe.pdf"),
            FileSnapshot(path: "/Users/huangzy/Workspace/caretclip/db/migrations/0042_add_source_index.sql", displayName: "0042_add_source_index.sql", isDirectory: false, utTypeIdentifier: "public.plain-text"),
        ], missing: [1], source: finder, pinned: true, minutesAgo: 6))

        // 4. Dark Terminal/Code Screenshot (1920 × 1080) — tests dark mode border contrast
        items.append(imageClip(width: 1920, height: 1080, hasAlpha: false, source: vscode, minutesAgo: 8) { ctx, size in
            drawDarkCodeScreenshot(ctx, size: size)
        })

        // 5. Vertical Long Screenshot (1200 × 12000, h/w = 10.0) — tests Fit Width, top-align, 4x zoom, 10,000px bug fix!
        items.append(imageClip(width: 1200, height: 12000, hasAlpha: false, source: chrome, minutesAgo: 10) { ctx, size in
            drawVerticalLongScreenshot(ctx, size: size)
        })

        // 6. Deep Long Document (600+ lines) — tests Tier-2 deep snippet window & TextKit 2 centering + ⌘G/⇧⌘G
        let deepDoc = buildDeepDocument()
        items.append(textClip(
            String(deepDoc.prefix(256)),
            fullText: deepDoc,
            source: vscode,
            minutesAgo: 12
        ))

        // 7. 9:16 Mobile Portrait Screenshot (1170 × 2532, h/w = 2.16 > 1.6) — tests Fit Width threshold feel
        items.append(imageClip(width: 1170, height: 2532, hasAlpha: false, source: wechat, minutesAgo: 15) { ctx, size in
            drawMobilePortraitScreenshot(ctx, size: size)
        })

        // 8. 1024 × 1024 Transparent PNG Logo (real alpha channel!) — tests 8pt checkerboard + 0.5pt border
        items.append(imageClip(width: 1024, height: 1024, hasAlpha: true, source: idea, minutesAgo: 18) { ctx, size in
            drawTransparentLogoPNG(ctx, size: size)
        })

        // 9. Formatted RichText (RTF with colored headings + polyphone 重庆分行)
        let (rtfData, rtfPlain) = buildSampleRTF()
        items.append(textClip(
            String(rtfPlain.prefix(256)),
            fullText: rtfPlain,
            source: lark,
            minutesAgo: 21,
            rtf: rtfData
        ))

        // 10. 3:4 Standard Portrait Image (1200 × 1600, h/w = 1.33 <= 1.6) — tests Fit All vs Fit Width boundary
        items.append(imageClip(width: 1200, height: 1600, hasAlpha: false, source: previewApp, minutesAgo: 25) { ctx, size in
            drawStandardPortraitPoster(ctx, size: size)
        })

        // 11. Ultrawide Panoramic Banner (3440 × 960, w/h = 3.58 > 2.6) — tests Fit All & extreme wide thumbnail
        items.append(imageClip(width: 3440, height: 960, hasAlpha: false, source: safari, minutesAgo: 28) { ctx, size in
            drawUltrawideTimeline(ctx, size: size)
        })

        // 12. 1,500-match Stress Document — tests 1,000 cap & "1/1000+" badge
        let stressDoc = (1 ... 1500).map { String(format: "[%04d] token checkpoint payload latency=0.42ms arena=tier1", $0) }.joined(separator: "\n")
        items.append(textClip(
            String(stressDoc.prefix(256)),
            fullText: stressDoc,
            source: vscode,
            minutesAgo: 31
        ))

        // 13. Natural Small Icon (128 × 128) — tests defaultScale <= 1.0 & double-click 100% <-> 200%, from Unknown source!
        items.append(imageClip(width: 128, height: 128, hasAlpha: true, source: .unknown, minutesAgo: 35) { ctx, size in
            drawSmallPixelBadge(ctx, size: size)
        })

        // 14. Unicode / CoreText Hang Stress (U+FFFC / U+200C / U+200B / ZWJ emoji / ß)
        let unicodeText = "富文本粘贴测试\u{FFFC}\u{200C}\u{200B}包含表情👨‍👩‍👧‍👦国旗🇨🇳与德语Straße前缀填充内容用于验证字符簇切分——这里是位于中后段的安全截断测试锚点确保零卡死。"
        items.append(textClip(unicodeText, source: safari, minutesAgo: 40))

        // 15. Multi-term Coverage Snippet Test
        let multiTermText = "swift 是一门注重安全与性能的系统语言，在构建原生 macOS 工具时我们经常需要处理窗口层级、事件监听与文本排版。而在实际架构落地上，结合 swift 与 appkit 的非激活 NSPanel 能力才能守住中文 IME 与光标锚点。"
        items.append(textClip(multiTermText, source: chrome, minutesAgo: 44))

        // 16. Chinese Polyphone & Initials Test (重/行/调/校/长/单)
        items.append(textClip(
            "关于重塑银行调校与长春单县会议纪要（2026 年度技术评审）",
            source: lark,
            minutesAgo: 48
        ))

        // 17. Source-Only Match Candidate (IntelliJ IDEA Ultimate)
        items.append(textClip(
            "git rebase -i origin/master && swift test --filter QuickPanelStateTests",
            source: idea,
            minutesAgo: 52
        ))

        // 18. Long Chinese App Name Truncation Test
        items.append(textClip(
            "系统代理 PAC 配置地址：http://127.0.0.1:7890/proxy.pac（仅局域网生效）",
            source: longCNApp,
            minutesAgo: 58
        ))

        // 19. Unknown Source SQL Query
        items.append(textClip(
            "SELECT clip_id, source_bundle_id, preview_title FROM clips WHERE kind = 'image' ORDER BY last_activity_at DESC;",
            source: .unknown,
            minutesAgo: 64
        ))

        // 20. Head-Zone URL Match (<= 30 visual units -> keeps prefix + .tail)
        items.append(textClip(
            "https://developer.apple.com/documentation/appkit/nsscrollview/magnification",
            source: chrome,
            minutesAgo: 70
        ))

        return items
    }

    // MARK: - Rich Document Generators

    private static func buildDeepDocument() -> String {
        var lines: [String] = [
            "# CaretClip v1.1 Architecture Notes — Nonactivating Panel & TextKit 2",
            "Summary: This long technical note verifies deep snippet window slicing and TextKit 2 two-phase centering.",
            "",
        ]
        for idx in 1 ... 420 {
            if idx == 18 {
                lines.append("Line 018: Use NSTextLayoutManager.renderingAttributesValidator to paint search highlights without mutating textStorage.")
            } else if idx == 140 {
                lines.append("Line 140: 财务对账备注：本季度由招商银行深圳高新园支行自动代扣云服务账单，凭证编号 CMB-2026-0140。")
            } else if idx == 260 {
                lines.append("Line 260: Deep reference — renderingAttributesValidator evaluates visible fragments only (~0.02 ms per frame).")
            } else if idx == 380 {
                lines.append("Line 380: Final check — renderingAttributesValidator paired with NSColor.findHighlightColor + NSColor.black ensures 19.56:1 contrast.")
            } else {
                lines.append(String(format: "Line %03d: Normal paragraph block discussing macOS 14 Sonoma AppKit layout fragments, viewport anchoring, and memory hygiene.", idx))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func buildSampleRTF() -> (Data, String) {
        let attr = NSMutableAttributedString()
        attr.append(NSAttributedString(string: "CaretClip v1.1 富文本预览与高亮验证\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 16),
            .foregroundColor: NSColor.systemBlue,
        ]))
        attr.append(NSAttributedString(string: "重要告警：深红色标题上的焦点高亮必须强制黑字黄底！\n\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 13),
            .foregroundColor: NSColor.systemRed,
        ]))
        attr.append(NSAttributedString(string: "1. 业务背景：本项目需对接重庆分行与招商银行清算网关，支持多音字（重/行/调/校）检索。\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.labelColor,
        ]))
        attr.append(NSAttributedString(string: "2. 关键契约：按 ⌘C 复制选中富文本时，绝不可把查找黄底带入剪贴板（由 TextKit 2 renderingAttributesValidator 保证）。\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.labelColor,
        ]))
        attr.append(NSAttributedString(string: "code: let highlight = NSColor.findHighlightColor // CaretClip RTF purity check\n", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.systemPurple,
        ]))
        let range = NSRange(location: 0, length: attr.length)
        let rtf = (try? attr.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])) ?? Data()
        return (rtf, attr.string)
    }

    // MARK: - CoreGraphics Realistic Image Generators

    private static func renderPNG(width: Int, height: Int, hasAlpha: Bool, draw: (CGContext, CGSize) -> Void) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = hasAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return Data() }

        // Use top-left origin for crisp UI drawing
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        if hasAlpha {
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        }
        draw(ctx, CGSize(width: width, height: height))

        guard let cgImage = ctx.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private static func downsampleThumbnail(_ png: Data, maxPixel: Int) -> NSImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let src = CGImageSourceCreateWithData(png as CFData, opts as CFDictionary),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func drawText(_ string: String, at point: CGPoint, fontSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, in ctx: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color,
        ]
        (string as NSString).draw(at: point, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func drawLightWebDashboard(_ ctx: CGContext, size: CGSize) {
        // Pure white web page background (stress-tests light-mode edge separation!)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))

        // Top nav bar
        ctx.setFillColor(NSColor(calibratedWhite: 0.96, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 110))
        ctx.setFillColor(NSColor(calibratedRed: 0.14, green: 0.44, blue: 0.95, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 56, y: 28, width: 54, height: 54))
        drawText("CaretClip Analytics — 2560×1440 Light Web Capture", at: CGPoint(x: 136, y: 36), fontSize: 38, weight: .bold, color: .black, in: ctx)

        // Left sidebar
        ctx.setFillColor(NSColor(calibratedWhite: 0.975, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 110, width: 420, height: size.height - 110))
        for i in 0 ..< 7 {
            let y = 170 + CGFloat(i) * 96
            ctx.setFillColor((i == 1 ? NSColor.systemBlue.withAlphaComponent(0.16) : NSColor(calibratedWhite: 0.91, alpha: 1)).cgColor)
            ctx.fill(CGRect(x: 36, y: y, width: 340, height: 64))
            drawText(["Overview", "Clipboard Speed", "Search Arena", "Memory Budget", "Highlights", "Sources", "Settings"][i],
                     at: CGPoint(x: 60, y: y + 14), fontSize: 28, weight: i == 1 ? .semibold : .regular, color: i == 1 ? .systemBlue : .darkGray, in: ctx)
        }

        // KPI cards
        let kpis = [("50k Search", "4.2 ms", NSColor.systemBlue), ("Memory", "28.4 MB", NSColor.systemGreen), ("Cold Launch", "140 ms", NSColor.systemOrange)]
        for (i, kpi) in kpis.enumerated() {
            let x = 480 + CGFloat(i) * 670
            ctx.setFillColor(NSColor(calibratedWhite: 0.97, alpha: 1).cgColor)
            ctx.fill(CGRect(x: x, y: 170, width: 620, height: 240))
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.85, alpha: 1).cgColor)
            ctx.setLineWidth(3)
            ctx.stroke(CGRect(x: x, y: 170, width: 620, height: 240))
            drawText(kpi.0, at: CGPoint(x: x + 36, y: 204), fontSize: 30, weight: .medium, color: .gray, in: ctx)
            drawText(kpi.1, at: CGPoint(x: x + 36, y: 266), fontSize: 78, weight: .bold, color: kpi.2, in: ctx)
        }

        // Bar chart area
        ctx.setFillColor(NSColor(calibratedWhite: 0.98, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 480, y: 470, width: 1960, height: 860))
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.86, alpha: 1).cgColor)
        ctx.stroke(CGRect(x: 480, y: 470, width: 1960, height: 860))
        drawText("Latency Distribution (ms) — Fine Detail Check", at: CGPoint(x: 520, y: 505), fontSize: 34, weight: .semibold, color: .black, in: ctx)
        let heights: [CGFloat] = [280, 410, 560, 490, 620, 380, 510, 670, 590, 460, 540, 610]
        for (i, h) in heights.enumerated() {
            let bx = 540 + CGFloat(i) * 152
            ctx.setFillColor((i % 3 == 0 ? NSColor.systemBlue : NSColor.systemTeal).cgColor)
            ctx.fill(CGRect(x: bx, y: 1260 - h, width: 100, height: h))
            drawText("T\(i + 1)", at: CGPoint(x: bx + 24, y: 1276), fontSize: 24, weight: .medium, color: .darkGray, in: ctx)
        }
    }

    private static func drawDarkCodeScreenshot(_ ctx: CGContext, size: CGSize) {
        // Pure dark editor surface (stress-tests dark-mode edge separation!)
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))

        // Window chrome bar
        ctx.setFillColor(NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.17, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 76))
        for (idx, col) in [NSColor.systemRed, NSColor.systemYellow, NSColor.systemGreen].enumerated() {
            ctx.setFillColor(col.cgColor)
            ctx.fillEllipse(in: CGRect(x: 32 + CGFloat(idx) * 38, y: 26, width: 24, height: 24))
        }
        drawText("PreviewDocument.swift — CaretClip (Dark 1920×1080)", at: CGPoint(x: 180, y: 22), fontSize: 26, weight: .medium, color: NSColor(calibratedWhite: 0.78, alpha: 1), in: ctx)

        let codeLines: [(String, NSColor)] = [
            ("import AppKit", .systemPink),
            ("import CaretClipCore", .systemPink),
            ("", .white),
            ("final class ZoomablePreviewScrollView: NSScrollView {", .systemCyan),
            ("    override var acceptsFirstMouse: Bool { true }", .systemGreen),
            ("    override func scrollWheel(with event: NSEvent) {", .systemYellow),
            ("        if event.modifierFlags.contains(.command) {", .white),
            ("            guard event.momentumPhase.isEmpty else { return }", .systemOrange),
            ("            applyCursorCenteredZoom(delta: event.scrollingDeltaY)", .white),
            ("            return", .systemPink),
            ("        }", .white),
            ("        super.scrollWheel(with: event)", .white),
            ("    }", .white),
            ("    // 1:1 physical pixel baseline & zero-bloat CALayer.contents", .systemGray),
            ("    // 1200×12000 @ 4x magnification -> +0.0 MB texture growth!", .systemTeal),
            ("}", .systemCyan),
        ]
        for (i, line) in codeLines.enumerated() {
            let y = 114 + CGFloat(i) * 56
            drawText(String(format: "%2d", i + 1), at: CGPoint(x: 34, y: y), fontSize: 26, weight: .regular, color: NSColor(calibratedWhite: 0.36, alpha: 1), in: ctx)
            drawText(line.0, at: CGPoint(x: 110, y: y), fontSize: 30, weight: .medium, color: line.1, in: ctx)
        }
    }

    private static func drawVerticalLongScreenshot(_ ctx: CGContext, size: CGSize) {
        // 1200 × 12000 realistic long article/log capture with clear numbered sections & fine readable text!
        ctx.setFillColor(NSColor(calibratedWhite: 0.985, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))

        // Top banner
        ctx.setFillColor(NSColor(calibratedRed: 0.12, green: 0.24, blue: 0.54, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 260))
        drawText("长截图阅读实测 · 1200 × 12000 px", at: CGPoint(x: 56, y: 56), fontSize: 54, weight: .bold, color: .white, in: ctx)
        drawText("顶部对齐 (Fit Width, y = 0) · 测试 10,000px 无截断 + 400% 锐利缩放", at: CGPoint(x: 56, y: 146), fontSize: 30, weight: .medium, color: NSColor(calibratedWhite: 0.88, alpha: 1), in: ctx)

        let accents: [NSColor] = [.systemBlue, .systemTeal, .systemIndigo, .systemPurple, .systemOrange, .systemGreen]
        let sectionCount = 38
        let sectionH: CGFloat = 300
        for s in 0 ..< sectionCount {
            let y = 300 + CGFloat(s) * sectionH
            let accent = accents[s % accents.count]
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 44, y: y, width: size.width - 88, height: sectionH - 28))
            ctx.setFillColor(accent.cgColor)
            ctx.fill(CGRect(x: 44, y: y, width: 14, height: sectionH - 28))
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.86, alpha: 1).cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(CGRect(x: 44, y: y, width: size.width - 88, height: sectionH - 28))

            drawText(String(format: "#%02d · 段落坐标 Y = %d px / 12000 px", s + 1, Int(y)),
                     at: CGPoint(x: 82, y: y + 26), fontSize: 34, weight: .bold, color: accent, in: ctx)
            drawText("测试字号可读性：在 348 pt 固定窄预览窗内，Fit Width 默认倍率应清晰辨认正文字迹，",
                     at: CGPoint(x: 82, y: y + 84), fontSize: 28, weight: .regular, color: .black, in: ctx)
            drawText("双指滚动/拖拽流畅平滑；双击或 ⌘0 切至 100% 物理像素时应保持当前中段位置不回顶。",
                     at: CGPoint(x: 82, y: y + 132), fontSize: 28, weight: .regular, color: .darkGray, in: ctx)
            drawText(String(format: "Detail ruler: [1px line check]  section=%02d  offset=%d..%d px  zoom-target=OK", s + 1, Int(y), Int(y + sectionH)),
                     at: CGPoint(x: 82, y: y + 194), fontSize: 24, weight: .medium, color: .gray, in: ctx)
        }

        // Bottom sentinel (beyond 10,000px to visually prove zero silent truncation!)
        let footerY = size.height - 260
        ctx.setFillColor(NSColor.systemGreen.withAlphaComponent(0.18).cgColor)
        ctx.fill(CGRect(x: 44, y: footerY, width: size.width - 88, height: 220))
        drawText("✅ 底部 12,000 px 终点标志（超越旧版 10,000 px 截断线）",
                 at: CGPoint(x: 82, y: footerY + 76), fontSize: 36, weight: .bold, color: .systemGreen, in: ctx)
    }

    private static func drawMobilePortraitScreenshot(_ ctx: CGContext, size: CGSize) {
        ctx.setFillColor(NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.97, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.62, blue: 0.36, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: 210))
        drawText("9:16 手机截图 · 1170 × 2532", at: CGPoint(x: 56, y: 84), fontSize: 46, weight: .bold, color: .white, in: ctx)

        for i in 0 ..< 11 {
            let y = 260 + CGFloat(i) * 198
            let isRight = i % 2 == 1
            let bubbleX: CGFloat = isRight ? 260 : 56
            ctx.setFillColor((isRight ? NSColor(calibratedRed: 0.58, green: 0.92, blue: 0.44, alpha: 1) : NSColor.white).cgColor)
            ctx.fill(CGRect(x: bubbleX, y: y, width: 850, height: 152))
            drawText("聊天记录第 \(i + 1) 条 (h/w = 2.16 > 1.6)", at: CGPoint(x: bubbleX + 34, y: y + 28), fontSize: 32, weight: .semibold, color: .black, in: ctx)
            drawText("检验 9:16 竖屏截图默认进入 Fit Width 的阅读体感", at: CGPoint(x: bubbleX + 34, y: y + 84), fontSize: 27, weight: .regular, color: .darkGray, in: ctx)
        }
    }

    private static func drawTransparentLogoPNG(_ ctx: CGContext, size: CGSize) {
        // Real alpha background (transparent!). White outer ring + white text + teal emblem to test alpha checkerboard!
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(38)
        ctx.strokeEllipse(in: CGRect(x: 110, y: 110, width: 804, height: 804))

        ctx.setFillColor(NSColor(calibratedRed: 0.10, green: 0.68, blue: 0.64, alpha: 0.92).cgColor)
        ctx.fillEllipse(in: CGRect(x: 240, y: 240, width: 544, height: 544))

        drawText("PNG", at: CGPoint(x: center.x - 140, y: center.y - 108), fontSize: 120, weight: .heavy, color: .white, in: ctx)
        drawText("ALPHA 1024×1024", at: CGPoint(x: center.x - 220, y: center.y + 44), fontSize: 48, weight: .bold, color: .white, in: ctx)
    }

    private static func drawStandardPortraitPoster(_ ctx: CGContext, size: CGSize) {
        ctx.setFillColor(NSColor(calibratedRed: 0.17, green: 0.16, blue: 0.25, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(NSColor(calibratedRed: 0.95, green: 0.56, blue: 0.24, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: 240, y: 260, width: 720, height: 720))
        drawText("3:4 常规竖图", at: CGPoint(x: 120, y: 1080), fontSize: 96, weight: .bold, color: .white, in: ctx)
        drawText("1200 × 1600 (h/w = 1.33 ≤ 1.6 → Fit All)", at: CGPoint(x: 120, y: 1230), fontSize: 44, weight: .medium, color: NSColor(calibratedWhite: 0.85, alpha: 1), in: ctx)
    }

    private static func drawUltrawideTimeline(_ ctx: CGContext, size: CGSize) {
        ctx.setFillColor(NSColor(calibratedRed: 0.96, green: 0.97, blue: 1.0, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        drawText("Ultrawide Panoramic Roadmap — 3440 × 960 (w/h = 3.58 > 2.6 → Fit All Centered)",
                 at: CGPoint(x: 90, y: 76), fontSize: 56, weight: .bold, color: NSColor(calibratedRed: 0.12, green: 0.20, blue: 0.42, alpha: 1), in: ctx)

        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setLineWidth(14)
        ctx.move(to: CGPoint(x: 140, y: 480))
        ctx.addLine(to: CGPoint(x: size.width - 140, y: 480))
        ctx.strokePath()

        let labels = ["v1.0 Launch", "Search Arena", "Source Filter", "Snippet Highlight", "Image Zoom", "v1.1 Ship"]
        for (i, label) in labels.enumerated() {
            let x = 220 + CGFloat(i) * 580
            ctx.setFillColor(NSColor.systemBlue.cgColor)
            ctx.fillEllipse(in: CGRect(x: x - 44, y: 436, width: 88, height: 88))
            drawText(label, at: CGPoint(x: x - 110, y: 560), fontSize: 44, weight: .semibold, color: .black, in: ctx)
        }
    }

    private static func drawSmallPixelBadge(_ ctx: CGContext, size: CGSize) {
        ctx.setFillColor(NSColor.systemIndigo.cgColor)
        ctx.fill(CGRect(x: 8, y: 8, width: size.width - 16, height: size.height - 16))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(4)
        ctx.stroke(CGRect(x: 12, y: 12, width: size.width - 24, height: size.height - 24))
        drawText("128", at: CGPoint(x: 24, y: 36), fontSize: 40, weight: .heavy, color: .white, in: ctx)
    }
}
