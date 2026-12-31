import CaretClipCore
import SwiftUI

struct BehaviorSettings: View {
    @Bindable var app: AppContainer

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
}
