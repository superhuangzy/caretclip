@testable import CaretClipApp
import Foundation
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
    let forbidden = ["AXIsProcessTrusted", "CGPreflightPostEventAccess", "NSPasteboard", "tccutil"]
    for (key, original) in english {
        let translated = try #require(chinese[key])
        #expect(original.matches(of: placeholder).map(\.output) == translated.matches(of: placeholder).map(\.output), "\(key)")
        for value in [original, translated] {
            #expect(!value.isEmpty, "\(key)")
            #expect(!forbidden.contains(where: value.localizedCaseInsensitiveContains), "\(key)")
        }
    }
}

@Test func localizedClipCountUsesSelectedLanguage() {
    let translated = Bundle.module.preferredLocalizations.first?.lowercased() == "zh-hans"
    let expected = translated ? "已暂停记录（剩余 7 分钟）" : "Capture paused (7 min left)"
    #expect(L10n.string("panel.timed", 7) == expected)
}

@Test(arguments: ["en", "zh-Hans"])
func imageRowLabels(_ language: String) throws {
    let localized = try strings(language)
    let labels = ["panel.imageTall", "panel.imageWide", "panel.imageTransparent"].compactMap { localized[$0] }
    #expect(labels == (language == "en" ? ["Tall", "Wide", "Transparent"] : ["长图", "超宽", "透明"]))
}

@Test(arguments: ["en", "zh-Hans"])
func clearingSearchHintSurvivesQueryTruncation(_ language: String) throws {
    let localized = try strings(language)
    let hint = try #require(localized["panel.clearSearchHint"])
    #expect(hint.contains("Esc"))
    #expect(!hint.contains("%@"))
    #expect(localized["panel.noMatches"]?.contains("%@") == true)
}
