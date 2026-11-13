import AppKit
import ApplicationServices
import Carbon

@MainActor
struct TextInserter {
    func prepareFocusedApplication() {
        guard AXIsProcessTrusted(), let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        let app = AXUIElementCreateApplication(pid)
        // Reading the application role activates Chromium's native accessibility tree.
        _ = attribute(kAXRoleAttribute, of: app)
        if let focus = element(kAXFocusedUIElementAttribute, of: app), isEditable(focus) { return }
        // Electron exposes this opt-in for third-party accessibility clients.
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    func insert(_ text: String) async throws {
        try await insert(text, frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                         pasteboard: .general)
    }

    private func insert(_ text: String, frontmostPID: pid_t?, pasteboard: NSPasteboard) async throws {
        try Task.checkCancellation()
        guard let pid = frontmostPID, pid != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else {
            try Self.copy(text, to: pasteboard)
            return
        }
        let app = AXUIElementCreateApplication(pid)
        guard let focus = element(kAXFocusedUIElementAttribute, of: app), isEditable(focus) else {
            try Self.copy(text, to: pasteboard)
            return
        }
        guard CGPreflightPostEventAccess() else {
            throw AudioInputError("macOS denied paste events. Quit AudioInput, reopen the current build, and check its Accessibility permission.")
        }

        let originalChange = pasteboard.changeCount
        var snapshot: [NSPasteboardItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw AudioInputError("The clipboard could not be preserved.")
                }
            }
            snapshot.append(copy)
        }
        guard pasteboard.changeCount == originalChange else {
            throw AudioInputError("The clipboard changed before insertion.")
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
            throw AudioInputError("Could not create paste events.")
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        try Task.checkCancellation()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let current = element(kAXFocusedUIElementAttribute, of: app), CFEqual(focus, current), isEditable(current),
              pasteboard.changeCount == originalChange else {
            throw AudioInputError("The input focus or clipboard changed before insertion.")
        }
        pasteboard.clearContents()
        let staged = pasteboard.setString(text, forType: .string)
        let ownedChange = pasteboard.changeCount
        if staged {
            down.postToPid(pid)
            up.postToPid(pid)
            // ponytail: paste has no delivery acknowledgment. Test the delay in target apps.
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) { done.resume() }
            }
        }
        if pasteboard.changeCount == ownedChange {
            pasteboard.clearContents()
            if !snapshot.isEmpty, !pasteboard.writeObjects(snapshot) {
                throw AudioInputError("Could not restore the clipboard after attempting to paste.")
            }
        }
        guard staged else { throw AudioInputError("Could not write to the clipboard.") }
    }

    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) throws {
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            throw AudioInputError("无法写入剪贴板。请重试。")
        }
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func element(_ name: String, of parent: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: parent), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func isWritable(_ name: String, of element: AXUIElement) -> Bool {
        var writable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &writable) == .success
            && writable.boolValue
    }

    private func isEditable(_ focus: AXUIElement) -> Bool {
        Self.isEditable(focus, field: element("AXEditableAncestor", of: focus) ?? focus,
                        attribute: { attribute($0, of: $1) },
                        isWritable: { isWritable($0, of: $1) })
    }

    private static func isEditable<Element>(_ focus: Element, field: Element,
                                            attribute: (String, Element) -> Any?,
                                            isWritable: (String, Element) -> Bool) -> Bool {
        for candidate in [focus, field] {
            guard (attribute(kAXSubroleAttribute, candidate) as? String) != kAXSecureTextFieldSubrole,
                  (attribute(kAXEnabledAttribute, candidate) as? Bool) != false else { return false }
        }
        if isWritable(kAXSelectedTextAttribute, field) { return true }
        guard let role = attribute(kAXRoleAttribute, field) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return false }
        if isWritable(kAXValueAttribute, field) { return true }
        // Native read-only views can allow selection, so use this signal only for Chromium.
        return attribute("ChromeAXNodeId", field) != nil
            && isWritable(kAXSelectedTextRangeAttribute, field)
    }

    static func selfCheck() async throws {
        let input: [String: Any] = [kAXRoleAttribute: kAXTextAreaRole, "ChromeAXNodeId": 1]
        for (field, writable, expected) in [
            (input, [kAXSelectedTextRangeAttribute], true),
            (input, [], false),
            ([kAXRoleAttribute: kAXTextAreaRole], [kAXSelectedTextRangeAttribute], false),
            (input.merging([kAXSubroleAttribute: kAXSecureTextFieldSubrole]) { _, new in new }, [kAXValueAttribute], false),
        ] {
            guard isEditable([:], field: field, attribute: { $1[$0] },
                             isWritable: { name, _ in writable.contains(name) }) == expected else {
                throw AudioInputError("Unexpected editable focus decision.")
            }
        }

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try copy("旧内容", to: pasteboard)
        let transcript = "稍后手动粘贴。"
        try await Self().insert(transcript, frontmostPID: nil, pasteboard: pasteboard)
        guard pasteboard.string(forType: .string) == transcript else {
            throw AudioInputError("Dictation did not copy the transcript when no input was focused.")
        }
    }
}
