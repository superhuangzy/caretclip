import AppKit

@MainActor
private final class PrototypeAppDelegate: NSObject, NSApplicationDelegate {
    private var controller: PrototypeController?

    func applicationDidFinishLaunching(_: Notification) {
        controller = PrototypeController()
    }
}

@MainActor
private func runPrototype() {
    let app = NSApplication.shared
    let delegate = PrototypeAppDelegate()
    app.delegate = delegate
    // Match ADR-0003: .accessory policy keeps host application active (NSApp.isActive == false)!
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        app.run()
    }
}

runPrototype()
