import AppKit
import ApplicationServices
import Carbon

@MainActor
struct TextInserter {
    func insert(_ text: String) async throws {
        guard AXIsProcessTrusted() else { throw AudioInputError("Grant AudioInput Accessibility access in System Settings.") }
        guard CGPreflightPostEventAccess() else {
            throw AudioInputError("macOS denied paste events. Quit AudioInput, reopen the current build, and check its Accessibility permission.")
        }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else {
            throw AudioInputError("No frontmost input application.")
        }
        let app = AXUIElementCreateApplication(pid)
        guard let focus = focusedElement(in: app), isEditable(focus) else {
            throw AudioInputError("No editable focused field.")
        }

        let pasteboard = NSPasteboard.general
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
              let current = focusedElement(in: app), CFEqual(focus, current), isEditable(current),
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

    private func focusedElement(in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func isEditable(_ element: AXUIElement) -> Bool {
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (subrole as? String) != kAXSecureTextFieldSubrole else { return false }
        var writable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success,
           writable.boolValue { return true }
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return false }
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success
            && writable.boolValue
    }
}
