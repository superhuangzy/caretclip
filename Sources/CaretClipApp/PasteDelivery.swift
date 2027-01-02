import Carbon
import CaretClipCore

@MainActor
struct SystemKeyboardLayoutKeyCodeResolver: KeyboardLayoutKeyCodeResolver {
    private let layout: TISInputSource?

    init(layout: TISInputSource? = nil) {
        self.layout = layout
    }

    func pasteKeyCode() -> CGKeyCode? {
        keyCode(for: "v")
    }

    @MainActor
    func keyCode(for character: Character, command: Bool = true) -> CGKeyCode? {
        if let current = layout ?? TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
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
    nonisolated static func waitForRelease(
        clock: some _Concurrency.Clock<Duration> = ContinuousClock(),
        flags: @Sendable () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) }
    ) async throws {
        try await clock.sleep(for: .milliseconds(30))
        let interference: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
        let deadline = clock.now.advanced(by: .milliseconds(180))
        while clock.now < deadline, !flags().intersection(interference).isEmpty {
            let next = clock.now.advanced(by: .milliseconds(5))
            try await clock.sleep(until: min(deadline, next), tolerance: .zero)
        }
        try Task.checkCancellation()
    }

    nonisolated func postPaste(keyCode: CGKeyCode, ifCurrent: @Sendable () -> Bool) async throws -> Bool {
        try await Self.waitForRelease()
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
        guard ifCurrent() else { return false }
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
        DiagnosticCategory.paste.log.debug("Paste submitted")
        return true
    }
}
