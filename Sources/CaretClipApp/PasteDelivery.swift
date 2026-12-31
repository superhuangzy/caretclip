import Carbon
import CaretClipCore

@MainActor
struct SystemKeyboardLayoutKeyCodeResolver: KeyboardLayoutKeyCodeResolver {
    func pasteKeyCode() -> CGKeyCode? {
        keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
    }

    @MainActor
    func keyCode(for character: Character, command: Bool = true) -> CGKeyCode? {
        if let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let key = keyCode(for: character, layout: current, command: command) { return key }
        guard let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return keyCode(for: character, layout: ascii, command: command)
    }

    private func keyCode(for character: Character, layout: TISInputSource, command: Bool) -> CGKeyCode? {
        guard let raw = TISGetInputSourceProperty(layout, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let keyboard = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { bytes in
            guard let table = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            // Dvorak – QWERTY ⌘ changes its layout while Command is held.
            for modifiers in command ? [UInt32(cmdKey >> 8), 0] : [0] {
                for code in CGKeyCode(0) ..< 128 {
                    var state: UInt32 = 0
                    var result: UniChar = 0
                    var length = 0
                    let status = UCKeyTranslate(
                        table, code, UInt16(kUCKeyActionDown), modifiers, keyboard,
                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, 1, &length, &result
                    )
                    if status == noErr, length == 1, let scalar = Unicode.Scalar(result),
                       Character(scalar).lowercased() == character.lowercased() { return code }
                }
            }
            return nil
        }
    }
}

struct SystemPasteEventPoster: PasteEventPoster {
    nonisolated func postPaste(keyCode: CGKeyCode) async throws {
        try await Task.sleep(for: .milliseconds(30))
        let interference: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
        let deadline = ContinuousClock.now + .milliseconds(180)
        while ContinuousClock.now < deadline, !CGEventSource.flagsState(.hidSystemState).intersection(interference).isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        try Task.checkCancellation()
        guard CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            DiagnosticCategory.paste.log.error("Paste delivery unavailable")
            throw CocoaError(.userCancelled)
        }
        let command = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x000008) // NX_DEVICELCMDKEYMASK
        down.flags = command
        up.flags = command
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
        DiagnosticCategory.paste.log.debug("Paste submitted")
    }
}
