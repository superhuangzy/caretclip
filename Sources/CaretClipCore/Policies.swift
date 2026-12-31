import Foundation

public struct RetentionPolicy: Sendable, Equatable, Codable {
    public var countLimit: Int?
    public var retentionDays: Int?
    public var byteLimit: Int64?

    public init(countLimit: Int? = 1000, retentionDays: Int? = nil, byteLimit: Int64? = 1024 * 1024 * 1024) {
        self.countLimit = countLimit
        self.retentionDays = retentionDays
        self.byteLimit = byteLimit
    }
}

public enum ClipFilter: String, Sendable, CaseIterable {
    case all, text, images, files, pinned
}

public enum PasteAction: String, Sendable, Codable {
    case original, plainText, copyOnly
}

public enum PlacementAnchor: Equatable, Sendable {
    case caret(CGRect)
    case compactControl(CGRect)
    case pointer(CGPoint)
    case center(CGRect)
    case statusItem(CGRect)
}

public enum AccessibilityAccessState: Sendable {
    case granted, pendingRestart, staleGrantSuspected, notGranted
}
