import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
