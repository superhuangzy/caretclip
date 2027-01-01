import CoreGraphics
import Foundation

public protocol Clock: Sendable {
    var now: Date { get }
}

public enum PasteboardAccessBehavior: Sendable {
    case `default`, ask, alwaysAllow, alwaysDeny
}

public protocol PasteboardClient: Sendable {
    var accessBehavior: PasteboardAccessBehavior { get }
    var changeCount: Int { get }
    func sourceMetadata() -> (bundleID: String, displayName: String?)?
    var types: Set<String> { get }
    func readItems() -> [PasteboardItemReader]
    func plainText(fromRTF data: Data) -> String?

    /// Clear, write all items, and return the resulting pasteboard change count.
    func replaceContents(with items: [[String: Data]]) throws -> Int
}

/// Keep the OS item and its lazy providers on the capture actor.
public struct PasteboardItemReader {
    public let types: Set<String>
    public let data: (String) -> Data?

    public init(types: Set<String>, data: @escaping (String) -> Data?) {
        self.types = types
        self.data = data
    }
}

public typealias Cancellation = @MainActor @Sendable () -> Void

public enum WorkspaceEvent: Sendable {
    case didDeactivateApplication(ClipSource, changeCount: Int)
    case screenSleep, screenWake
    case systemSleep, systemWake
    case lowPowerModeChanged(Bool)
}

@MainActor
public protocol WorkspaceMonitor: Sendable {
    var frontmostApplication: ClipSource { get }
    var isLowPowerModeEnabled: Bool { get }
    var isScreenAwake: Bool { get }
    /// Deliver deactivations on the notification turn, before an already scheduled poll can run.
    func observe(_ receive: @escaping @MainActor @Sendable (WorkspaceEvent) -> Void) -> Cancellation
}

@MainActor
public protocol Scheduler: Sendable {
    func schedule(
        after delay: TimeInterval, repeating interval: TimeInterval?, tolerance: TimeInterval,
        _ action: @escaping @MainActor @Sendable () async -> Void
    ) -> Cancellation
}

@MainActor
public protocol PowerActivityController: Sendable {
    func beginActivity()
    func endActivity()
}

public struct AccessibilityFocus: Equatable, Sendable {
    public var caret: CGRect?
    public var control: CGRect?
    public var isSecure: Bool

    public init(caret: CGRect? = nil, control: CGRect? = nil, isSecure: Bool = false) {
        self.caret = caret
        self.control = control
        self.isSecure = isSecure
    }
}

@MainActor
public protocol AccessibilityProbe: Sendable {
    var axTrusted: Bool { get }
    var postEventAccess: Bool { get }
    var isSecureEventInputEnabled: Bool { get }
    func focusedElement() async -> AccessibilityFocus
    func requestAccess()
    func resetAccessibility(bundleID: String) async throws
}

/// Paste delivery crosses actors with the resolved key code only.
@MainActor
public protocol KeyboardLayoutKeyCodeResolver: Sendable {
    func pasteKeyCode() -> CGKeyCode?
}

public protocol PasteEventPoster: Sendable {
    /// Check clipboard ownership after the focus delay, immediately before dispatch.
    func postPaste(keyCode: CGKeyCode, ifCurrent: @Sendable () -> Bool) async throws -> Bool
}

public enum LoginItemStatus: Sendable {
    case enabled, notRegistered, requiresApproval, notFound

    public var canToggle: Bool { self == .enabled || self == .notRegistered }
}

@MainActor
public protocol LoginItemClient: Sendable {
    var status: LoginItemStatus { get }
    var launchedAsLoginItem: Bool { get }
    func refresh()
    func setEnabled(_ enabled: Bool) async throws
    func openSystemSettingsLoginItems()
}

public protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public protocol FileExistenceProbing: Sendable {
    func fileExists(atPath path: String) -> Bool
}
