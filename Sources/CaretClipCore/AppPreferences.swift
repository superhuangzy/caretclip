public enum PlacementStrategy: String, Sendable, Codable, CaseIterable {
    case caretFirst, pointer, screenCenter, statusItem
}

public enum DefaultPasteAction: String, Sendable, Codable, CaseIterable {
    case autoPaste, copyOnly
}

public enum PreviewTrigger: String, Sendable, Codable, CaseIterable {
    case spaceAndHover, spaceOnly
}

public struct HotKeyBinding: Sendable, Codable, Equatable {
    public let carbonKeyCode: Int
    public let carbonModifiers: Int

    public init(carbonKeyCode: Int, carbonModifiers: Int) {
        self.carbonKeyCode = carbonKeyCode
        self.carbonModifiers = carbonModifiers
    }
}

public enum SourceShortcut: Sendable, Codable, Equatable {
    case `default`, custom(HotKeyBinding), disabled
}

public enum StatusNotice: Sendable {
    case recoverClipboard, restart, authorize, update
}

public struct AppPreferences: Sendable, Codable, Equatable {
    public var completedWelcome = false
    public var launchAtLogin = false
    // kVK_ANSI_V, shiftKey | cmdKey. Keep Carbon and KeyboardShortcuts in the app target.
    public var showHistoryShortcut: HotKeyBinding? = HotKeyBinding(carbonKeyCode: 9, carbonModifiers: 0x0300)
    public var pauseShortcut: HotKeyBinding?
    public var ignoreNextShortcut: HotKeyBinding?
    public var sourceShortcut = SourceShortcut.default
    public var holdToCycle = true
    public var placement = PlacementStrategy.caretFirst
    public var defaultPaste = DefaultPasteAction.autoPaste
    public var moveToTop = true
    public var previewTrigger = PreviewTrigger.spaceAndHover
    public var retentionPolicy = RetentionPolicy()
    public var privacy = CapturePrivacy()
    public var checkForUpdates = true
    public private(set) var lastKnownAccessibilityGrantedBuild: String?
    public var dismissedAccessibilityBuild: String?

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        completedWelcome = try values.decode(Bool.self, forKey: .completedWelcome)
        launchAtLogin = try values.decode(Bool.self, forKey: .launchAtLogin)
        showHistoryShortcut = try values.decodeIfPresent(HotKeyBinding.self, forKey: .showHistoryShortcut)
        pauseShortcut = try values.decodeIfPresent(HotKeyBinding.self, forKey: .pauseShortcut)
        ignoreNextShortcut = try values.decodeIfPresent(HotKeyBinding.self, forKey: .ignoreNextShortcut)
        sourceShortcut = try values.decodeIfPresent(SourceShortcut.self, forKey: .sourceShortcut) ?? .default
        holdToCycle = try values.decode(Bool.self, forKey: .holdToCycle)
        placement = try values.decode(PlacementStrategy.self, forKey: .placement)
        defaultPaste = try values.decode(DefaultPasteAction.self, forKey: .defaultPaste)
        moveToTop = try values.decode(Bool.self, forKey: .moveToTop)
        previewTrigger = try values.decode(PreviewTrigger.self, forKey: .previewTrigger)
        retentionPolicy = try values.decode(RetentionPolicy.self, forKey: .retentionPolicy)
        privacy = try values.decode(CapturePrivacy.self, forKey: .privacy)
        checkForUpdates = try values.decode(Bool.self, forKey: .checkForUpdates)
        lastKnownAccessibilityGrantedBuild = try values.decodeIfPresent(String.self, forKey: .lastKnownAccessibilityGrantedBuild)
        dismissedAccessibilityBuild = try values.decodeIfPresent(String.self, forKey: .dismissedAccessibilityBuild)
    }

    public func shouldWelcome(launchedAsLoginItem: Bool, relaunched: Bool) -> Bool {
        !completedWelcome && !launchedAsLoginItem && !relaunched
    }

    public func statusNotice(capture: CaptureState, access: AccessibilityAccessState, updateAvailable: Bool) -> StatusNotice? {
        if capture == .accessDenied { return .recoverClipboard }
        if defaultPaste == .autoPaste, access != .granted {
            return access == .pendingRestart ? .restart : .authorize
        }
        return updateAvailable ? .update : nil
    }

    public mutating func accessibility(
        axTrusted: Bool, postEventAccess: Bool, currentBuild: String = AppIdentity.buildVersion
    ) -> AccessibilityAccessState {
        if axTrusted {
            guard postEventAccess else { return .pendingRestart }
            lastKnownAccessibilityGrantedBuild = currentBuild
            return .granted
        }
        if let lastKnownAccessibilityGrantedBuild, lastKnownAccessibilityGrantedBuild != currentBuild {
            return .staleGrantSuspected
        }
        return .notGranted
    }

    public func showsAccessBanner(_ state: AccessibilityAccessState, currentBuild: String = AppIdentity.buildVersion) -> Bool {
        defaultPaste == .autoPaste && state != .granted && dismissedAccessibilityBuild != currentBuild
    }
}
