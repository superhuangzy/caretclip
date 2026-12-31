import CaretClipCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsCopy: Sendable {
    case upgrade, environment

    func write(to pipeline: CapturePipeline, diagnostics: DiagnosticSummary) async throws {
        let text = switch self {
        case .upgrade: "brew upgrade --cask superhuangzy/tap/caretclip"
        case .environment: diagnostics.environment
        }
        try await pipeline.write(.plainText(text), source: .unknown)
    }
}

struct AboutSettings: View {
    @Bindable var app: AppContainer
    @State private var copied: SettingsCopy?
    @State private var exporting = false
    private let repository = URL(string: "https://github.com/superhuangzy/caretclip")!

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: AppIdentity.productName).font(.title2.bold())
                        Text(L10n.string("about.version", AppIdentity.marketingVersion, AppIdentity.buildVersion))
                            .foregroundStyle(.secondary)
                        HStack {
                            Link(L10n.string("about.license"), destination: repository.appending(path: "blob/HEAD/LICENSE"))
                            Link(L10n.string("about.repository"), destination: repository)
                            Link(L10n.string("about.reportIssue"), destination: repository.appending(path: "issues/new"))
                        }
                    }
                }
            }
            Section {
                Toggle(L10n.string("updates.automatic"), isOn: $app.preferences.checkForUpdates)
                HStack {
                    Button(L10n.string("menu.checkUpdates")) { Task { await app.updates.check() } }
                        .disabled(app.updates.status == .checking)
                    switch app.updates.status {
                    case .idle, .updateAvailable: EmptyView()
                    case .checking: ProgressView(L10n.string("updates.checking")).controlSize(.small)
                    case .upToDate: Text(L10n.string("updates.current"))
                    case .unavailable: Text(L10n.string("updates.error")).foregroundStyle(.secondary)
                    }
                }
                if let update = app.updates.availableUpdate {
                    Text(L10n.string("updates.available", update.version.replacing(/^v/, with: ""))).font(.headline)
                    HStack {
                        Link(L10n.string("updates.releaseNotes"), destination: update.releaseURL)
                        if let download = update.downloadURL {
                            Link(L10n.string("updates.download"), destination: download)
                        }
                    }
                    copyButton(.upgrade, title: "updates.copyCommand")
                    if update.requiresAccessibilityRegrant {
                        Text(L10n.string("updates.permission")).foregroundStyle(.secondary)
                    }
                    if !update.notes.isEmpty {
                        Text(verbatim: update.notes).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Section {
                Button(L10n.string("diagnostics.export"), action: export).disabled(exporting)
                copyButton(.environment, title: "diagnostics.copy")
                Text(L10n.string("diagnostics.scope")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func copyButton(_ action: SettingsCopy, title: String) -> some View {
        HStack {
            Button(L10n.string(title)) {
                Task {
                    copied = nil
                    do {
                        try await action.write(to: app.capture.pipeline, diagnostics: app.diagnostics)
                        copied = action
                    } catch {
                        NSAlert.showError("diagnostics.copyError")
                    }
                }
            }
            if copied == action {
                Label(L10n.string("diagnostics.copied"), systemImage: "checkmark").foregroundStyle(.secondary)
            }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = L10n.string("diagnostics.filename")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let report = try await app.diagnostics.exportedReport()
                try await Task.detached(priority: .userInitiated) {
                    try report.write(to: url, atomically: true, encoding: .utf8)
                }.value
            } catch {
                NSAlert.showError("diagnostics.error")
            }
        }
    }
}
