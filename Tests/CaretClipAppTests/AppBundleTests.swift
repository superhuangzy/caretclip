@testable import CaretClipApp
import Foundation
import Testing

@Test func menuBarAppUsesBuildSettings() throws {
    let plist = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App/Info.plist")
    let data = try Data(contentsOf: plist)
    let value = try PropertyListSerialization.propertyList(from: data, format: nil)
    let info = try #require(value as? [String: Any])
    #expect(info["LSUIElement"] as? Bool == true)
    #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
    #expect(info["CFBundleLocalizations"] as? [String] == ["en", "zh-Hans"])
    #expect(info["CFBundleIdentifier"] as? String == "$(PRODUCT_BUNDLE_IDENTIFIER)")
    #expect(info["CFBundleName"] as? String == "$(PRODUCT_NAME)")
    #expect(info["CFBundleDisplayName"] as? String == "$(PRODUCT_NAME)")
    #expect(info["CFBundleShortVersionString"] as? String == "$(MARKETING_VERSION)")
    #expect(info["CFBundleVersion"] as? String == "$(CURRENT_PROJECT_VERSION)")
    #expect(info["LSMinimumSystemVersion"] as? String == "$(MACOSX_DEPLOYMENT_TARGET)")
}

@Test func onlyAnExplicitPositivePredecessorRequestsSilentRelaunch() {
    let option = "--relaunched-from-pid"
    for arguments in [[], [option], [option, "0"], [option, "-1"], [option, "abc"]] {
        #expect(AppLaunch(arguments: arguments).previousPID == nil)
    }
    #expect(AppLaunch(arguments: ["CaretClip", option, "124"]).previousPID == 124)
}

@Test func simultaneousStartsCannotOpenTheSameHistory() throws {
    let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = try #require(try AppLaunch.claimDirectory(directory))
    #expect(try AppLaunch.claimDirectory(directory) == nil)
    try first.close()
    let next = try #require(try AppLaunch.claimDirectory(directory))
    try next.close()
}
