import Foundation

public struct AppIdentity: Sendable {
    public static let productName = "CaretClip"
    public static let releaseBundleID = "io.github.superhuangzy.caretclip"
    public static let developmentSuffix = ".dev"
    public static let marketingVersion = "1.0.3"
    public static let buildVersion = "4"
    public static let minimumSystemVersion = "14.0"

    public static let current = AppIdentity(bundleID: Bundle.main.bundleIdentifier)
    public let bundleID: String

    public init(bundleID: String?) {
        self.bundleID = bundleID ?? Self.releaseBundleID + Self.developmentSuffix
    }

    public var dataDirectory: URL {
        URL.applicationSupportDirectory.appending(component: bundleID, directoryHint: .isDirectory)
    }

    public var thumbnailDirectory: URL {
        URL.cachesDirectory.appending(path: "\(bundleID)/thumbs", directoryHint: .isDirectory)
    }

    public var logSubsystem: String { bundleID }
    public var defaultsDomain: String { bundleID }
    public var internalPasteboardType: String { "\(bundleID).internal" }
}
