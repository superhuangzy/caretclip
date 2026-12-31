import CaretClipCore
import Foundation
import Testing

@Test func identityMatchesBuildSettings() throws {
    let config = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../Config/AppIdentity.xcconfig")
    let lines = try String(contentsOf: config, encoding: .utf8).split(whereSeparator: \.isNewline)
    var settings: [String: String] = [:]
    for line in lines {
        let parts = line.components(separatedBy: " = ")
        try #require(parts.count == 2)
        try #require(settings.updateValue(parts[1], forKey: parts[0]) == nil)
    }
    #expect(settings == [
        "PRODUCT_NAME": AppIdentity.productName,
        "PRODUCT_BUNDLE_IDENTIFIER": AppIdentity.releaseBundleID,
        "DEV_BUNDLE_SUFFIX": AppIdentity.developmentSuffix,
        "MARKETING_VERSION": AppIdentity.marketingVersion,
        "CURRENT_PROJECT_VERSION": AppIdentity.buildVersion,
        "MACOSX_DEPLOYMENT_TARGET": AppIdentity.minimumSystemVersion,
    ])
}

@Test func unbundledExecutableUsesDevelopmentIdentity() {
    let identity = AppIdentity(bundleID: nil)
    #expect(identity.bundleID == "io.github.superhuangzy.caretclip.dev")
    #expect(AppIdentity.current.bundleID == (Bundle.main.bundleIdentifier ?? identity.bundleID))
}

@Test(arguments: ["io.github.superhuangzy.caretclip", "io.github.superhuangzy.caretclip.dev"])
func runtimeResourcesFollowBundleIdentifier(bundleID: String) {
    let identity = AppIdentity(bundleID: bundleID)
    #expect(identity.dataDirectory.pathComponents.suffix(2) == ["Application Support", bundleID])
    #expect(identity.thumbnailDirectory.pathComponents.suffix(3) == ["Caches", bundleID, "thumbs"])
    #expect(identity.logSubsystem == bundleID)
    #expect(identity.defaultsDomain == bundleID)
    #expect(identity.internalPasteboardType == "\(bundleID).internal")
}
