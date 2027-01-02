import AppKit
import CaretClipCore

enum StatusIcon: String, CaseIterable {
    case active, paused, ignoreNextCopy, accessDenied

    init(_ state: CaptureState) {
        self = switch state {
        case .active: .active
        case .paused(.ignoreNextCopy): .ignoreNextCopy
        case .paused: .paused
        case .accessDenied: .accessDenied
        }
    }

    @MainActor var image: NSImage? {
        // An extensionless name lets AppKit combine SVG and both PNG scales.
        let image = Bundle.module.image(forResource: "status-\(rawValue)")
        image?.isTemplate = true
        image?.accessibilityDescription = L10n.string("status.\(rawValue)")
        return image
    }
}
