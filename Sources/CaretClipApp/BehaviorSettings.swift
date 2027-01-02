import CaretClipCore
import SwiftUI

struct BehaviorSettings: View {
    @Bindable var app: AppContainer
    @State private var sourceRecorder = SourceShortcutRecorder()

    var body: some View {
        Form {
            Section {
                ForEach(AppShortcut.allCases, id: \.self) { action in
                    LabeledContent(L10n.string("behavior.\(action.rawValue)")) {
                        ShortcutRecorder(action: action, preferences: $app.preferences)
                    }
                }
                Toggle(isOn: $app.preferences.holdToCycle) {
                    Text(L10n.string("behavior.holdToCycle"))
                    Text(L10n.string("behavior.holdToCycleHint"))
                }
            }
            panelShortcuts
            Section {
                Picker(L10n.string("behavior.placement"), selection: $app.preferences.placement) {
                    Text(L10n.string("behavior.caret")).tag(PlacementStrategy.caretFirst)
                    Text(L10n.string("behavior.pointer")).tag(PlacementStrategy.pointer)
                    Text(L10n.string("behavior.screen")).tag(PlacementStrategy.screenCenter)
                    Text(L10n.string("behavior.menuBar")).tag(PlacementStrategy.statusItem)
                }
                Picker(selection: $app.preferences.defaultPaste) {
                    Text(L10n.string("behavior.autoPaste")).tag(DefaultPasteAction.autoPaste)
                    Text(L10n.string("behavior.copyOnly")).tag(DefaultPasteAction.copyOnly)
                } label: {
                    Text(L10n.string("behavior.defaultAction"))
                    if app.preferences.defaultPaste == .copyOnly {
                        Text(L10n.string("behavior.copyOnlyHint"))
                    }
                }
                Toggle(L10n.string("behavior.moveToTop"), isOn: $app.preferences.moveToTop)
                Picker(L10n.string("behavior.preview"), selection: $app.preferences.previewTrigger) {
                    Text(L10n.string("behavior.spaceAndHover")).tag(PreviewTrigger.spaceAndHover)
                    Text(L10n.string("behavior.spaceOnly")).tag(PreviewTrigger.spaceOnly)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var panelShortcuts: some View {
        let binding = app.keyboard.sourceBinding(for: app.preferences.sourceShortcut)
        let title = sourceRecorder.isRecording ? L10n.string("behavior.pressShortcut") :
            binding?.displayName ?? L10n.string("behavior.recordShortcut")
        return Section {
            LabeledContent(L10n.string("behavior.currentApp")) {
                Button(title) { sourceRecorder.start(in: app) }
                    .disabled(sourceRecorder.isRecording)
                    .accessibilityLabel(L10n.string("behavior.recordShortcut"))
                    .accessibilityValue(title)
                    .help(L10n.string("behavior.recordShortcut"))
                Button { sourceRecorder.save(.disabled, in: app) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .disabled(app.preferences.sourceShortcut == .disabled)
                    .accessibilityLabel(L10n.string("behavior.clearShortcut"))
                    .help(L10n.string("behavior.clearShortcut"))
                Button(L10n.string("behavior.resetDefault")) { sourceRecorder.save(.default, in: app) }
            }
        } header: {
            Text(L10n.string("behavior.panelShortcuts"))
        } footer: {
            Text(L10n.string("behavior.panelShortcutsHint"))
        }
        .onDisappear { sourceRecorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in sourceRecorder.stop() }
        .alert(L10n.string(sourceRecorder.error == .missingModifier ? "behavior.missingModifier" : "behavior.shortcutConflict"),
               isPresented: Binding(get: { sourceRecorder.error != nil }, set: { if !$0 { sourceRecorder.error = nil } }))
        {
            Button(L10n.string("action.ok")) {}
        }
    }
}
