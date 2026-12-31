import AppKit

enum StatusIcon: String {
    case active, paused, ignoreNextCopy, accessDenied

    @MainActor var image: NSImage? {
        // An extensionless name lets AppKit combine SVG and both PNG scales.
        let image = Bundle.module.image(forResource: "status-\(rawValue)")
        image?.isTemplate = true
        image?.accessibilityDescription = L10n.string("status.\(rawValue)")
        return image
    }
}
