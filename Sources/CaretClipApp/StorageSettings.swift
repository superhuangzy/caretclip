import CaretClipCore
import SwiftUI

extension NSAlert {
    static func confirm(_ title: String, message: String, action: String, cancel: String = "action.cancel",
                        critical: Bool = false) -> Bool
    {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = L10n.string(message)
        alert.alertStyle = critical ? .critical : .warning
        let cancelButton = alert.addButton(withTitle: L10n.string(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        alert.window.defaultButtonCell = cancelButton.cell as? NSButtonCell
        let confirm = alert.addButton(withTitle: L10n.string(action))
        confirm.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func showError(_ key: String) {
        let alert = NSAlert()
        alert.messageText = L10n.string(key)
        alert.addButton(withTitle: L10n.string("action.ok"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

@MainActor @Observable
final class StorageControls {
    let app: AppContainer
    private(set) var usage: StorageUsage?
    private(set) var failed = false
    private(set) var busy = false
    private var refreshing = false

    init(app: AppContainer) {
        self.app = app
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            usage = try await app.store.storageUsage()
            failed = false
        } catch {
            failed = true
        }
    }

    private func change(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { NSAlert.showError("storage.error") }
            await refresh()
        }
    }

    func clearCache() {
        change { [app] in try await app.store.clearThumbnails() }
    }

    func clear(_ scope: ClearScope) {
        change { [app] in
            while true {
                let preview = try await app.store.previewClear(scope)
                if scope == .all {
                    guard NSAlert.confirm(L10n.string("erase.warning"), message: "erase.message",
                                          action: "erase.continue", critical: true),
                        NSAlert.confirm(L10n.string("erase.title", preview.pinnedCount), message: "erase.message",
                                        action: "erase.confirm", critical: true) else { return }
                } else {
                    guard NSAlert.confirm(L10n.string("clear.title", preview.historyCount),
                                          message: "clear.message", action: "clear.confirm") else { return }
                }
                if try await app.store.clear(scope, confirming: preview) { return }
            }
        }
    }

    func changePolicy(_ policy: RetentionPolicy) {
        guard policy != app.preferences.retentionPolicy else { return }
        change { [app] in
            while true {
                let preview = try await app.store.previewRetention(policy)
                if preview.count > 0 {
                    guard NSAlert.confirm(L10n.string("retention.title", preview.count), message: "retention.message",
                                          action: "retention.confirm", cancel: "retention.cancel") else { return }
                }
                if try await app.applyRetention(confirming: preview) { return }
            }
        }
    }
}

struct StorageSettings: View {
    let controls: StorageControls
    private var policy: Binding<RetentionPolicy> {
        Binding(get: { controls.app.preferences.retentionPolicy }, set: { controls.changePolicy($0) })
    }

    var body: some View {
        Form {
            Section {
                Picker(L10n.string("storage.maxCount"), selection: policy.countLimit) {
                    ForEach([200, 500, 1000, 5000, 10000], id: \.self) { count in
                        Text(count.formatted()).tag(Optional(count))
                    }
                    Text(L10n.string("storage.unlimited")).tag(Int?.none)
                }
                Picker(L10n.string("storage.retention"), selection: policy.retentionDays) {
                    ForEach([7, 30, 90], id: \.self) { days in
                        Text(L10n.string("storage.days", days)).tag(Optional(days))
                    }
                    Text(L10n.string("storage.year")).tag(Optional(365))
                    Text(L10n.string("storage.forever")).tag(Int?.none)
                }
                Picker(L10n.string("storage.diskBudget"), selection: policy.byteLimit) {
                    ForEach([200, 500, 1024, 2048, 5120], id: \.self) { megabytes in
                        let bytes = Int64(megabytes) * 1024 * 1024
                        Text(size(bytes)).tag(Optional(bytes))
                    }
                    Text(L10n.string("storage.unlimited")).tag(Int64?.none)
                }
            }
            Section {
                if controls.failed {
                    Text(L10n.string("storage.error"))
                } else if let usage = controls.usage {
                    let limit = controls.app.preferences.retentionPolicy.byteLimit
                    LabeledContent(L10n.string("storage.history"), value: size(usage.historyBytes))
                    if let limit, limit > 0 {
                        ProgressView(value: min(1, Double(usage.historyBytes) / Double(limit)))
                            .accessibilityLabel(L10n.string("storage.diskBudget"))
                    }
                    LabeledContent(L10n.string("storage.pinned"), value: size(usage.pinnedBytes))
                    LabeledContent(L10n.string("storage.cache")) {
                        Text(size(usage.thumbnailBytes))
                        Button(L10n.string("storage.clearCache"), action: controls.clearCache)
                    }
                } else {
                    ProgressView(L10n.string("storage.calculating")).controlSize(.small)
                }
                HStack {
                    Text(L10n.string("storage.timeMachine")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.string("storage.showInFinder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([AppIdentity.current.dataDirectory])
                    }
                }
            }
            Section {
                Button(L10n.string("storage.clearHistory")) { controls.clear(.history) }
                Button(L10n.string("storage.eraseAll"), role: .destructive) { controls.clear(.all) }
            }
        }
        .formStyle(.grouped)
        .disabled(controls.busy)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}
