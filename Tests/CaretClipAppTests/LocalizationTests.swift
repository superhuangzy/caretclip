@testable import CaretClipApp
import CaretClipCore
import Foundation
import SwiftUI
import Testing

private func strings(_ language: String) throws -> [String: String] {
    let url = try #require(Bundle.module.url(
        forResource: "Localizable",
        withExtension: "strings",
        subdirectory: nil,
        localization: language
    ))
    // A missing localization must fail even if Bundle finds the English fallback.
    #expect(url.deletingLastPathComponent().lastPathComponent.lowercased() == "\(language.lowercased()).lproj")
    let data = try Data(contentsOf: url)
    return try PropertyListDecoder().decode([String: String].self, from: data)
}

@Test func localizedStringsMatch() throws {
    let english = try strings("en")
    let chinese = try strings("zh-Hans")
    #expect(english["welcome.title"] == "Welcome to CaretClip")
    #expect(chinese["welcome.title"] == "欢迎使用 CaretClip")
    #expect(english.keys == chinese.keys)
    let placeholder = /%(?:\d+\$)?[-+ #0']*[\d*]*(?:\.[\d*]+)?(?:hh|ll|[hljztLq])?[@diuoxXfFeEgGaAcCsSp%]/
    let forbidden = [
        "AXIsProcessTrusted", "CGPreflightPostEventAccess", "NSPasteboard", "tccutil",
        "NSTextLayoutManager", "NSLayoutManager", "NSTextView", "CGImageSource", "NSScrollView", "CALayer",
    ]
    for (key, original) in english {
        let translated = try #require(chinese[key])
        #expect(original.matches(of: placeholder).map(\.output) == translated.matches(of: placeholder).map(\.output), "\(key)")
        for value in [original, translated] {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(key)")
            #expect(!forbidden.contains(where: value.localizedCaseInsensitiveContains), "\(key)")
        }
    }
}

@Test func localizedClipCountUsesSelectedLanguage() {
    let translated = Bundle.module.preferredLocalizations.first?.lowercased() == "zh-hans"
    let expected = translated ? "已暂停记录（剩余 7 分钟）" : "Capture paused (7 min left)"
    #expect(L10n.string("panel.timed", 7) == expected)
}

@Test func localizedKeysMatchAppReferences() throws {
    let keys = try Set(strings("en").keys)
    let namespaces = Set(keys.compactMap { $0.split(separator: ".").first })
    let app = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/CaretClipApp")
    let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
    var references: Set<String> = []
    var families: Set<String> = []
    for case let url as URL in files where url.pathExtension == "swift" {
        let source = try String(contentsOf: url, encoding: .utf8).replacing(#/(?m)^\h*//.*$/#, with: "")
        let direct = source.matches(of: #/L10n\.string\(\s*"([^"\\]*)"\s*[,)]/#)
        references.formUnion(direct.map { String($0.1) })
        // Alerts, menus, ternaries and button helpers also pass key literals indirectly.
        for literal in source.matches(of: #/"((\w+)\.\w+)"/#) where namespaces.contains(literal.2) {
            references.insert(String(literal.1))
        }
        let tabs = source.matches(of: #/add\(\s*"(\w+)",\s*icon:/#)
        references.formUnion(tabs.map { "settings.\($0.1)" })
        let dynamic = source.matches(of: #/L10n\.string\(\s*"(\w+)\.(?:\\\(|"\s*\+)/#)
        families.formUnion(dynamic.map { String($0.1) })
    }
    #expect(families == ["settings", "panel", "behavior", "status"])
    references.formUnion(ClipFilter.allCases.map { "panel.\($0.rawValue)" })
    references.formUnion(AppShortcut.allCases.map { "behavior.\($0.rawValue)" })
    references.formUnion(StatusIcon.allCases.map { "status.\($0.rawValue)" })
    #expect(references.subtracting(keys).sorted() == [], "Missing keys")
    #expect(keys.subtracting(references).sorted() == [], "Unused keys")
}

@Test(arguments: ["en", "zh-Hans"])
func imageRowLabels(_ language: String) throws {
    let localized = try strings(language)
    let labels = ["panel.imageTall", "panel.imageWide", "panel.imageTransparent"].compactMap { localized[$0] }
    #expect(labels == (language == "en" ? ["Tall", "Wide", "Transparent"] : ["长图", "超宽", "透明"]))
}

@Test(arguments: ["en", "zh-Hans"])
func clearingSearchHintsSurviveQueryAndSourceTruncation(_ language: String) throws {
    let localized = try strings(language)
    let english = language == "en"
    #expect(localized["panel.clearSearchHint"] == (english ? "(press Esc to clear)" : "（按 Esc 清除搜索）"))
    #expect(localized["panel.clearSourceHint"] == (english ? "(press Esc to clear filter)" : "（按 Esc 清除筛选）"))
    for key in ["panel.noMatches", "panel.emptySource"] {
        let title = try #require(localized[key])
        #expect(title.contains("%@") && !title.contains("Esc"), "\(key)")
    }
}

@MainActor @Test(arguments: ["en", "zh-Hans"])
func emptyPanelRendersTheWholeEscapeHintBelowLongTitles(_ language: String) throws {
    let localized = try strings(language)
    func inkSize(_ view: some View, belowTitle: Bool) throws -> CGSize {
        let renderer = ImageRenderer(content: view.font(.system(size: 11)).frame(width: 340, height: 110))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        // The secondary line is separated from the two-line title by six points.
        let region = CGRect(x: 0, y: 122, width: 680, height: 98)
        let bitmap = try NSBitmapImageRep(cgImage: belowTitle ? #require(image.cropping(to: region)) : image)
        var ink = CGRect.null
        for y in 0 ..< bitmap.pixelsHigh {
            for x in 0 ..< bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        try #require(!ink.isNull)
        return ink.size
    }
    for (titleKey, hintKey) in [("panel.noMatches", "panel.clearSearchHint"), ("panel.emptySource", "panel.clearSourceHint")] {
        let format = try #require(localized[titleKey])
        let title = String(format: format, String(repeating: "应用程序名称 Long Name ", count: 50))
        let hint = try #require(localized[hintKey])
        let reference = try inkSize(Text(hint).fixedSize().foregroundStyle(.secondary), belowTitle: false)
        let actual = try inkSize(PanelEmptyState(title: title, hint: hint), belowTitle: true)
        #expect(abs(actual.width - reference.width) <= 2 && abs(actual.height - reference.height) <= 2)
    }
}

@Test(arguments: ["en", "zh-Hans"])
func panelVoiceOverLabelsAndShortcuts(_ language: String) throws {
    let localized = try strings(language)
    let english = language == "en"
    #expect(localized["behavior.panelShortcuts"] == (english ? "Panel Shortcuts" : "面板内快捷键"))
    #expect(localized["behavior.currentApp"] == (english ? "Filter to Current App" : "仅看当前前台应用"))
    #expect(localized["behavior.resetDefault"] == (english ? "Reset Default" : "恢复默认"))
    #expect(localized["behavior.spaceAndHover"] == (english ? "Keyboard or Hover" : "键盘或悬停"))
    #expect(localized["behavior.spaceOnly"] == (english ? "Keyboard Only (Space / ⌘Y)" : "仅键盘（空格 / ⌘Y）"))
    #expect(localized["panel.filterBySource"] == (english ? "Filter by Source" : "按来源筛选"))
    #expect(localized["panel.filteredBySource"] == (english ? "Filtered by source: %@" : "按来源筛选：%@"))
    #expect(localized["panel.clearSource"] == (english ? "Clear source filter" : "清除来源筛选"))
    #expect(localized["panel.previousMatch"] == (english ? "Previous Match" : "上一处命中"))
    #expect(localized["panel.nextMatch"] == (english ? "Next Match" : "下一处命中"))
    #expect(localized["panel.matchCount"] == (english ? "Match %d of %@" : "第 %d 处，共 %@ 处命中"))
    #expect(localized["panel.zoomOut"] == (english ? "Zoom Out" : "缩小"))
    #expect(localized["panel.zoomIn"] == (english ? "Zoom In" : "放大"))
    #expect(localized["panel.zoomLevel"] == (english ? "Zoom %d%%, toggle Fit and %d%%" : "当前缩放 %d%%，切换适配与 %d%%"))
}
