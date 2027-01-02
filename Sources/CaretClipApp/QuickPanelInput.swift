import Carbon
import CaretClipCore
import SwiftUI

@MainActor
final class QuickPanelInput: NSObject, NSTextFieldDelegate {
    let panel: QuickPanelState
    private let keyboard: SystemKeyboardLayoutKeyCodeResolver
    private weak var field: NSTextField?
    var onEffect: ((QuickPanelEffect) -> Void)?

    init(panel: QuickPanelState, keyboard: SystemKeyboardLayoutKeyCodeResolver) {
        self.panel = panel
        self.keyboard = keyboard
    }

    var editor: NSTextView? { field?.currentEditor() as? NSTextView }

    var composition: (hasMarkedText: Bool, characterPickerVisible: Bool) {
        let picker = NSApp?.windows.contains { $0.isVisible && $0.className.contains("CharacterPicker") } == true
        return (editor?.hasMarkedText() == true, picker)
    }

    var acceptsActions: Bool {
        let input = composition
        return panel.isVisible && !input.hasMarkedText && !input.characterPickerVisible
    }

    func chooseSource(_ source: ClipSource?, toggle: Bool = false) {
        guard acceptsActions else { return }
        let previous = panel.searchQuery
        if toggle, let source { panel.toggleSource(source) } else { panel.setSource(source) }
        updateQuery(from: previous)
        focus()
    }

    func sourceMenu(_ groups: [SourceGroup]) -> NSMenu {
        // NSMenu tracking can consume the Space key-up.
        panel.preview.cancelSpace()
        let menu = NSMenu(title: L10n.string("panel.filterBySource"))
        func add(_ title: String, _ source: ClipSource?, selected: Bool = false) {
            let item = menu.addItem(withTitle: title, action: #selector(selectSource), keyEquivalent: "")
            item.target = self
            item.representedObject = source
            item.state = selected ? .on : .off
        }
        if let host = panel.host { add(L10n.string("panel.currentApp", host.panelName), host) }
        add(L10n.string("panel.allSources"), nil, selected: !panel.searchQuery.hasSourceFilter)
        if !groups.isEmpty { menu.addItem(.separator()) }
        let names = Dictionary(grouping: groups, by: \.source.panelName)
        for group in groups {
            var name = group.source.panelName
            if names[name]?.count != 1, let id = group.source.bundleID { name += " — \(id)" }
            add("\(name)  (\(group.count))", group.source, selected: panel.searchQuery.selects(group.source))
        }
        return menu
    }

    @objc private func selectSource(_ item: NSMenuItem) {
        chooseSource(item.representedObject as? ClipSource)
    }

    func makeField() -> NSTextField {
        let field = SearchField(frame: .zero)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13.5)
        field.maximumNumberOfLines = 1
        field.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.contentType = NSTextContentType(rawValue: "CaretClip.historyQuery")
        field.placeholderString = L10n.string("panel.search")
        field.delegate = self
        self.field = field
        return field
    }

    func focus() {
        if editor == nil { field?.window?.makeFirstResponder(field) }
        configureEditor()
    }

    private func updateQuery(from previous: SearchQuery) {
        guard let field, previous.raw != panel.query else { return }
        let selection = editor?.selectedRange()
        field.stringValue = panel.query
        if let selection, previous.freeText == panel.query {
            editor?.setSelectedRange(previous.selectionInFreeText(selection))
        }
    }

    func reset() {
        field?.abortEditing()
        field?.stringValue = ""
    }

    private func configureEditor() {
        guard let editor else { return }
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.inlinePredictionType = .no
    }

    func controlTextDidBeginEditing(_: Notification) { configureEditor() }

    func controlTextDidChange(_: Notification) {
        guard let field, editor?.hasMarkedText() != true else { return }
        panel.query = field.stringValue
    }

    func control(_: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let event = NSApp?.currentEvent
        let code = event?.type == .keyDown ? event?.keyCode : nil
        guard let key = command(selector, flags: event?.modifierFlags ?? [], keyCode: code) else { return false }
        return send(key, marked: textView.hasMarkedText())
    }

    @discardableResult
    func send(_ key: QuickPanelKey, marked: Bool = false) -> Bool {
        let guardState = composition
        let previous = panel.searchQuery
        let effect = panel.handle(key, hasMarkedText: marked || guardState.hasMarkedText,
                                  characterPickerVisible: guardState.characterPickerVisible, pointer: NSEvent.mouseLocation)
        guard effect != .passThrough else { return false }
        updateQuery(from: previous)
        onEffect?(effect)
        return true
    }

    static func copyTarget(responder: NSTextView?, editor: NSTextView?, preview: NSTextView?) -> NSTextView? {
        [responder, editor, preview].compactMap(\.self).first { $0.selectedRange().length > 0 }
    }

    func handle(_ event: NSEvent, preview: NSTextView? = nil, onShortcut: ((PreviewShortcut) -> Void)? = nil) -> Bool {
        let code = Int(event.keyCode)
        if event.type == .keyUp { return code == kVK_Space && send(.spaceUp) }
        let input = composition
        if input.hasMarkedText || input.characterPickerVisible {
            // The IME may consume Escape before the field delegate sees it. Disarm Cycle now.
            if code == kVK_Escape {
                panel.handle(.escape, hasMarkedText: input.hasMarkedText, characterPickerVisible: input.characterPickerVisible)
            }
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let responder = (event.window ?? NSApp?.keyWindow)?.firstResponder as? NSTextView
        if code == kVK_Delete, flags.isEmpty, !event.isARepeat, let editor, editor === responder,
           editor.string.isEmpty, editor.selectedRange() == NSRange(location: 0, length: 0)
        {
            return send(.backspace)
        }
        if let key = keyboard.panelShortcut(code: event.keyCode, flags: flags) {
            if case .copy = key, let target = Self.copyTarget(responder: responder, editor: editor, preview: preview) {
                if target === responder { return send(.copy(hasSelection: true)) }
                target.copy(nil)
                return true
            }
            if event.isARepeat, key == .togglePin || key == .delete { return true }
            return send(key)
        }
        if let shortcut = keyboard.previewShortcut(code: event.keyCode, flags: flags) {
            if shortcut == .toggle { return event.isARepeat || send(.togglePreview) }
            if panel.preview.mode != .hidden { onShortcut?(shortcut) }
            return true
        }
        if !flags.isDisjoint(with: [.option, .control, .command]),
           let binding = keyboard.sourceBinding(for: panel.preferences.sourceShortcut), binding == HotKeyBinding(event: event)
        {
            return event.isARepeat || send(.currentApp)
        }
        if code == kVK_Escape, panel.phase == .armed || panel.phase == .cycling { return send(.escape) }
        // During search, AppKit delivers these commands through the field editor after input methods.
        guard editor == nil || field?.window?.isKeyWindow == false, flags.isEmpty || flags == .shift else { return false }
        switch code {
        case kVK_Escape: return send(.escape)
        case kVK_Tab: return send(flags == .shift ? .backTab : .tab)
        case kVK_Return, kVK_ANSI_KeypadEnter: return send(flags == .shift ? .shiftEnter : .enter)
        case kVK_UpArrow: return send(.up)
        case kVK_DownArrow: return send(.down)
        default: return false
        }
    }

    func command(_ selector: Selector, flags: NSEvent.ModifierFlags, keyCode: CGKeyCode? = nil) -> QuickPanelKey? {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertLineBreak(_:)):
            guard let keyCode, Int(keyCode) == kVK_Return || Int(keyCode) == kVK_ANSI_KeypadEnter else { return nil }
            switch flags.intersection([.command, .shift, .option, .control]) {
            case []: return .enter
            case .shift: return .shiftEnter
            case .command: return .commandEnter
            default: return nil
            }
        case #selector(NSResponder.cancelOperation(_:)): return .escape
        case #selector(NSResponder.moveUp(_:)): return .up
        case #selector(NSResponder.moveDown(_:)): return .down
        case #selector(NSResponder.insertTab(_:)): return .tab
        case #selector(NSResponder.insertBacktab(_:)): return .backTab
        default: return nil
        }
    }
}

enum PreviewShortcut {
    case toggle, nextMatch, previousMatch, zoomIn, zoomOut, resetZoom
}

extension SystemKeyboardLayoutKeyCodeResolver {
    static let slotKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    func previewShortcut(code: CGKeyCode, flags: NSEvent.ModifierFlags) -> PreviewShortcut? {
        let flags = flags.intersection([.command, .shift, .option, .control])
        guard flags == .command || flags == [.command, .shift] else { return nil }
        let key = Int(code)
        if key == kVK_ANSI_KeypadEquals || key == kVK_ANSI_KeypadPlus || code == keyCode(for: "=") { return .zoomIn }
        if code == keyCode(for: "g") { return flags.contains(.shift) ? .previousMatch : .nextMatch }
        guard flags == .command else { return nil }
        if key == kVK_ANSI_KeypadMinus || code == keyCode(for: "-") { return .zoomOut }
        if key == kVK_ANSI_Keypad0 || code == keyCode(for: "0") { return .resetZoom }
        if code == keyCode(for: "y") { return .toggle }
        return nil
    }

    func panelShortcut(code: CGKeyCode, flags: NSEvent.ModifierFlags) -> QuickPanelKey? {
        let key = Int(code)
        switch flags.intersection([.command, .shift, .option, .control]) {
        case .command, [.command, .shift]:
            if let index = Self.slotKeys.firstIndex(of: key) { return .slot(index + 1, plainText: flags.contains(.shift)) }
            guard !flags.contains(.shift) else { return nil }
            if key == kVK_Return || key == kVK_ANSI_KeypadEnter { return .commandEnter }
            if key == kVK_UpArrow { return .first }
            if key == kVK_DownArrow { return .last }
            if code == keyCode(for: "c") { return .copy(hasSelection: false) }
            if code == keyCode(for: ",") { return .settings }
        case .option:
            if key == kVK_Delete { return .delete }
            if key == kVK_UpArrow { return .optionUp }
            if key == kVK_DownArrow { return .optionDown }
            if code == keyCode(for: "p", command: false) { return .togglePin }
        case .control:
            if code == keyCode(for: "n", command: false) { return .controlN }
            if code == keyCode(for: "p", command: false) { return .controlP }
        case []:
            if key == kVK_Space { return .spaceDown }
            if key == kVK_Home { return .first }
            if key == kVK_End { return .last }
            if key == kVK_PageUp { return .pageUp }
            if key == kVK_PageDown { return .pageDown }
        default: break
        }
        return nil
    }
}

private final class SearchField: NSTextField {
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
}

struct PanelSearchField: NSViewRepresentable {
    let input: QuickPanelInput
    let query: SearchQuery

    func makeNSView(context _: Context) -> NSTextField { input.makeField() }

    func updateNSView(_ field: NSTextField, context _: Context) {
        guard input.editor?.hasMarkedText() != true else { return }
        let placeholder = L10n.string(query.selectedSource == nil ? "panel.search" : "panel.searchInSource")
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if field.stringValue != query.raw { field.stringValue = query.raw }
    }
}
