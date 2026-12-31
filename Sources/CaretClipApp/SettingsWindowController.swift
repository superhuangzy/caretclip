import CaretClipCore
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
    enum Tab: Int {
        case general, behavior, storage, privacy, about
    }

    private final class Tabs: NSTabViewController {
        var didSelect: (() -> Void)?

        override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
            super.tabView(tabView, didSelect: tabViewItem)
            didSelect?()
        }
    }

    private let tabs = Tabs()
    var selectedTab: Tab? { Tab(rawValue: tabs.selectedTabViewItemIndex) }

    init(app: AppContainer, storage: StorageControls, didSelect: @escaping () -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 576, height: 506),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init(window: window)
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        tabs.title = L10n.string("settings.title")
        add("general", icon: "gearshape", view: GeneralSettings(app: app))
        add("behavior", icon: "keyboard", view: BehaviorSettings(app: app))
        add("storage", icon: "internaldrive", view: StorageSettings(controls: storage))
        @Bindable var app = app
        add("privacy", icon: "hand.raised", view: PrivacySettings(privacy: $app.preferences.privacy))
        add("about", icon: "info.circle", view: AboutSettings(app: app))
        tabs.selectedTabViewItemIndex = Tab.general.rawValue
        tabs.didSelect = didSelect
        window.title = L10n.string("settings.title")
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.contentViewController = tabs
        window.setContentSize(NSSize(width: 576, height: 506))
        window.center()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func select(_ tab: Tab) {
        tabs.selectedTabViewItemIndex = tab.rawValue
    }

    private func add(_ key: String, icon: String, view: some View) {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        let item = NSTabViewItem(viewController: host)
        item.identifier = key
        item.label = L10n.string("settings.\(key)")
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: item.label)
        tabs.addTabViewItem(item)
    }
}

@MainActor
final class WelcomeWindowController: NSWindowController {
    init(app: AppContainer) {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        let view = WelcomeView(app: app) { [weak window] in window?.performClose(nil) }.frame(width: 480)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.minSize, .maxSize]
        window.title = L10n.string("welcome.title")
        window.isReleasedWhenClosed = false
        window.contentViewController = host
        window.setContentSize(host.sizeThatFits(in: NSSize(width: 480, height: 700)))
        window.center()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }
}
