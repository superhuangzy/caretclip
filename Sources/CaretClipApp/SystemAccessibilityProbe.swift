import AppKit
import ApplicationServices
import Carbon
import CaretClipCore

private typealias Focus = (caret: CGRect?, control: CGRect?, isSecure: Bool)

@MainActor
struct SystemAccessibilityProbe: AccessibilityProbe {
    var axTrusted: Bool { AXIsProcessTrusted() }
    var postEventAccess: Bool { CGPreflightPostEventAccess() }
    var isSecureEventInputEnabled: Bool { IsSecureEventInputEnabled() }

    func focusedElement() async -> (caret: CGRect?, control: CGRect?, isSecure: Bool) {
        guard !isSecureEventInputEnabled else { return (nil, nil, true) }
        guard axTrusted else { return (nil, nil, false) }
        let deadline = DispatchTime.now() + .milliseconds(200)
        let (results, continuation) = AsyncStream<Focus>.makeStream()
        // AX IPC is synchronous and can outlive task cancellation. Bound the entire lookup, including focus.
        let queue = DispatchQueue.global(qos: .userInitiated)
        queue.asyncAfter(deadline: deadline) { continuation.finish() }
        queue.async {
            defer { continuation.finish() }
            if let query = CaretQuery(deadline: deadline) {
                let focus = query.resolve()
                if DispatchTime.now() < deadline { continuation.yield(focus) }
            }
        }
        for await result in results { return result }
        return (nil, nil, false)
    }

    func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        openSettings()
    }

    func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func resetAccessibility(bundleID: String) async throws {
        guard bundleID == AppIdentity.current.bundleID else { throw CocoaError(.validationMissingMandatoryProperty) }
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleID]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteNoPermission) }
        }.value
        openSettings()
    }
}

private struct CaretQuery {
    let element: AXUIElement
    let deadline: DispatchTime

    init?(deadline: DispatchTime) {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var focus: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focus) == .success,
              let focus, CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        element = focus as! AXUIElement
        self.deadline = deadline
    }

    func resolve() -> Focus {
        let subrole = read(kAXSubroleAttribute) as? String
        let role = read(kAXRoleAttribute) as? String
        guard role != kAXSecureTextFieldSubrole, subrole != kAXSecureTextFieldSubrole,
              !IsSecureEventInputEnabled() else { return (nil, nil, true) }
        let search = subrole == kAXSearchFieldSubrole
        let control = frame()
        let caret = markerBounds() ?? insertionBounds(search: search) ?? lineBounds()
        let compact = role == kAXTextFieldRole || role == kAXComboBoxRole || search
        if let caret, control?.insetBy(dx: -32, dy: -32).contains(CGPoint(x: caret.minX, y: caret.midY)) != false {
            return (caret, nil, false)
        }
        if compact, let control, control.height <= 80 { return (nil, control, false) }
        return (nil, nil, false)
    }

    private func read(_ key: String, parameter: CFTypeRef? = nil) -> CFTypeRef? {
        let now = DispatchTime.now()
        guard now < deadline else { return nil }
        AXUIElementSetMessagingTimeout(element, Float(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1e9)
        var value: CFTypeRef?
        let status: AXError = if let parameter {
            AXUIElementCopyParameterizedAttributeValue(element, key as CFString, parameter, &value)
        } else {
            AXUIElementCopyAttributeValue(element, key as CFString, &value)
        }
        return status == .success ? value : nil
    }

    private func unpack(_ raw: CFTypeRef?, _ type: AXValueType, into value: inout some BitwiseCopyable) -> Bool {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(raw as! AXValue, type, &value)
    }

    private func frame() -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard unpack(read(kAXPositionAttribute), .cgPoint, into: &origin),
              unpack(read(kAXSizeAttribute), .cgSize, into: &size),
              origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func rect(_ raw: CFTypeRef?) -> CGRect? {
        var rect = CGRect.zero
        guard unpack(raw, .cgRect, into: &rect), rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.size.width >= 0, (4 ... 200).contains(rect.size.height) else { return nil }
        return rect
    }

    private func markerBounds() -> CGRect? {
        guard let marker = read("AXSelectedTextMarkerRange") else { return nil }
        return rect(read("AXBoundsForTextMarkerRange", parameter: marker))
    }

    private func bounds(_ location: Int, _ length: Int) -> CGRect? {
        var range = CFRange(location: location, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return nil }
        return rect(read(kAXBoundsForRangeParameterizedAttribute, parameter: value))
    }

    private func insertionBounds(search: Bool) -> CGRect? {
        var selection = CFRange()
        guard unpack(read(kAXSelectedTextRangeAttribute), .cfRange, into: &selection), selection.location >= 0 else { return nil }
        let location = selection.location
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let jetBrains = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("com.jetbrains.") == true
        if !jetBrains, var caret = bounds(location, 0) {
            if search, let character = bounds(location, 1) ?? bounds(max(0, location - 1), 1) {
                caret.origin.y = character.minY
                caret.size.height = character.height
            }
            return caret
        }
        if let next = bounds(location, 1) { return next }
        guard location > 0 else { return nil }
        // An empty final line starts at EOF. Use only line geometry, never the host's text.
        if read(kAXNumberOfCharactersAttribute) as? Int == location,
           let line = read(kAXInsertionPointLineNumberAttribute) as? Int, line > 0,
           let last = lineRange(line), last.location == location, last.length == 0,
           let previous = lineRange(line - 1), let row = bounds(previous.location, previous.length)
        {
            return CGRect(x: row.minX, y: row.maxY, width: 0, height: row.height)
        }
        guard let previous = bounds(location - 1, 1) else { return nil }
        return CGRect(x: previous.maxX, y: previous.minY, width: 0, height: previous.height)
    }

    private func lineRange(_ line: Int) -> CFRange? {
        var range = CFRange()
        guard unpack(read(kAXRangeForLineParameterizedAttribute, parameter: line as NSNumber), .cfRange, into: &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return range
    }

    private func lineBounds() -> CGRect? {
        guard let line = read(kAXInsertionPointLineNumberAttribute) as? Int, line >= 0, let range = lineRange(line) else { return nil }
        return bounds(range.location, range.length)
    }
}
