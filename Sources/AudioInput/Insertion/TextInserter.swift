import AppKit
import ApplicationServices
import Carbon
import os

@MainActor
struct TextInserter {
    private let log = Logger(subsystem: "local.audio-input", category: "dictation")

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

    func insert(_ text: String) async throws -> InsertionOutcome {
        try await insert(text, frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                         pasteboard: .general)
    }

    private func insert(_ text: String, frontmostPID: pid_t?, pasteboard: NSPasteboard) async throws -> InsertionOutcome {
        try Task.checkCancellation()
        guard let pid = frontmostPID, pid != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else {
            try Self.copy(text, to: pasteboard)
            return .copiedToClipboard
        }
        let app = AXUIElementCreateApplication(pid)
        guard let focus = element(kAXFocusedUIElementAttribute, of: app), isEditable(focus) else {
            try Self.copy(text, to: pasteboard)
            return .copiedToClipboard
        }
        let field = element("AXEditableAncestor", of: focus) ?? focus

        let originalChange = pasteboard.changeCount
        guard let snapshot = Self.snapshotClipboard(from: pasteboard) else {
            throw AudioInputError("The clipboard could not be preserved.")
        }
        guard pasteboard.changeCount == originalChange else {
            throw AudioInputError("The clipboard changed before insertion.")
        }
        guard let paste = pasteAction(for: app, pid: pid) else {
            throw AudioInputError("无法提交粘贴。请检查辅助功能权限。")
        }
        let (valueBefore, selection, hasPlaceholderBaseline) = try await Self.readInsertionBaseline {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let current = element(kAXFocusedUIElementAttribute, of: app),
                  CFEqual(focus, current), isEditable(current) else {
                throw AudioInputError("The input focus changed before insertion.")
            }
            let value = stringAttribute(kAXValueAttribute, of: field)
            let range = selectedRange(of: field)
            let isPlaceholder = Self.hasPlaceholderBaseline(
                valueBefore: value, selection: range,
                placeholder: { self.stringAttribute(kAXPlaceholderValueAttribute, of: field) },
                domClasses: {
                    let fieldClasses = self.attribute("AXDOMClassList", of: field) as? [String] ?? []
                    if CFEqual(current, field) { return fieldClasses }
                    let focusClasses = self.attribute("AXDOMClassList", of: current) as? [String] ?? []
                    return fieldClasses + focusClasses
                }
            )
            return (value, range, isPlaceholder)
        }
        try Task.checkCancellation()
        guard pasteboard.changeCount == originalChange else {
            throw AudioInputError("The clipboard changed before insertion.")
        }
        let (staged, ownedChange) = Self.stageClipboard(text, on: pasteboard)
        guard staged else {
            Self.restoreClipboard(snapshot, to: pasteboard, ifChangeCountIs: ownedChange)
            throw AudioInputError("Could not write to the clipboard.")
        }
        guard pasteboard.changeCount == ownedChange else {
            throw AudioInputError("The clipboard changed before insertion.")
        }
        let sent = paste.send()
        log.info("Paste: path=\(paste.path, privacy: .public) target=\(pid, privacy: .public) accepted=\(sent, privacy: .public)")
        guard sent else {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + InsertionConfirmation.clipboardHold) {
                    continuation.resume()
                }
            }
            Self.restoreClipboard(snapshot, to: pasteboard, ifChangeCountIs: ownedChange)
            throw AudioInputError("输入框未接受粘贴请求。")
        }
        // Paste has no delivery acknowledgment. Poll accessibility evidence up to a
        // bound instead of waiting one fixed interval and deciding once.
        let placeholderResetText = hasPlaceholderBaseline ? text : nil
        let conclusion = await InsertionConfirmation.confirm(
            inserted: text, valueBefore: valueBefore, selection: selection,
            allowPlaceholderReset: hasPlaceholderBaseline,
            sample: { [self] in
                self.confirmationSample(
                    pid: pid, focus: focus, field: field, app: app,
                    placeholderResetText: placeholderResetText
                )
            },
            afterClipboardHold: {
                Self.restoreClipboard(snapshot, to: pasteboard, ifChangeCountIs: ownedChange)
            }
        )
        if conclusion == .submitted(.unreadableTarget) {
            log.notice("Paste baseline unavailable: target=\(pid, privacy: .public) valueReadable=\(valueBefore != nil, privacy: .public) selectionReadable=\(selection != nil, privacy: .public)")
        }
        return Self.outcome(from: conclusion, pid: pid, focus: focus, field: field, text: text)
    }

    private static func readInsertionBaseline(
        _ sample: () throws -> (value: String?, selection: NSRange?, hasPlaceholderBaseline: Bool)
    ) async throws -> (value: String?, selection: NSRange?, hasPlaceholderBaseline: Bool) {
        let first = try sample()
        if let value = first.value, let selection = first.selection,
           InsertionSafety.isValidRange(selection, utf16Count: value.utf16.count) {
            return first
        }
        try await Task.sleep(for: .seconds(InsertionConfirmation.interval))
        return try sample()
    }

    private static func hasPlaceholderBaseline(
        valueBefore: String?, selection: NSRange?,
        placeholder: () -> String?, domClasses: () -> [String]
    ) -> Bool {
        guard let valueBefore, let selection,
              selection.length == 0, selection.location > 0 else { return false }
        let trimmedBefore = valueBefore.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBefore.isEmpty { return true }
        if let placeholder = placeholder() {
            let trimmedPlaceholder = placeholder.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedPlaceholder.isEmpty, trimmedBefore == trimmedPlaceholder { return true }
        }
        let emptyClasses: Set<String> = ["ql-blank", "is-editor-empty", "is-empty"]
        return domClasses().contains { emptyClasses.contains($0) }
    }

    func replace(
        _ credential: InsertionCredential, with text: String,
        isCancelled: @escaping () -> Bool, onWriteIssued: @escaping () -> Void
    ) async -> ReplacementResult {
        guard AXIsProcessTrusted() else {
            return ReplacementResult(outcome: .failed(.accessibilityDenied), path: .axSelectedText)
        }
        guard credential.pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == credential.pid else {
            return ReplacementResult(outcome: .failed(.focusChanged), path: .axSelectedText)
        }
        let app = AXUIElementCreateApplication(credential.pid)
        guard let focus = element(kAXFocusedUIElementAttribute, of: app) else {
            return ReplacementResult(outcome: .failed(.focusChanged), path: .axSelectedText)
        }
        let field = element("AXEditableAncestor", of: focus) ?? focus
        guard CFEqual(focus, credential.focus) || CFEqual(field, credential.field) else {
            return ReplacementResult(outcome: .failed(.focusChanged), path: .axSelectedText)
        }
        guard isEditable(focus), isWritable(kAXSelectedTextRangeAttribute, of: field) else {
            return ReplacementResult(outcome: .failed(.targetNotEditable), path: .axSelectedText)
        }
        var target = InsertionSafety.ReplacementTarget(
            sameTarget: { [self] in self.isCurrentTarget(credential, app: app, field: field) },
            currentValue: { [self] in self.stringAttribute(kAXValueAttribute, of: field) },
            currentSelection: { [self] in self.selectedRange(of: field) },
            setSelection: { [self] range in self.setSelectedRange(range, of: field) },
            setSelectedText: { replacement in
                let result = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, replacement as CFString)
                onWriteIssued()
                return result == .success
            }
        )
        let canPaste = pasteAction(for: app, pid: credential.pid) != nil
        if canPaste {
            target.pasteSelectedText = { [self] replacement in
                await self.pasteReplacement(replacement, into: credential, isCancelled: isCancelled, onWriteIssued: onWriteIssued)
            }
        }
        let canWriteSelectedText = isWritable(kAXSelectedTextAttribute, of: field)
        guard canWriteSelectedText || canPaste else {
            return ReplacementResult(outcome: .failed(.pastePermissionDenied), path: .directedPaste)
        }
        return await InsertionSafety.replace(
            original: credential.transcript, replacement: text, range: credential.utf16Range, target: target,
            directedPaste: !canWriteSelectedText, isCancelled: isCancelled
        )
    }

    private func pasteReplacement(
        _ text: String, into credential: InsertionCredential,
        isCancelled: () -> Bool, onWriteIssued: () -> Void
    ) async -> Bool {
        let pasteboard = NSPasteboard.general
        let originalChange = pasteboard.changeCount
        guard let snapshot = Self.snapshotClipboard(from: pasteboard),
              pasteboard.changeCount == originalChange else { return false }
        let app = AXUIElementCreateApplication(credential.pid)
        guard let paste = pasteAction(for: app, pid: credential.pid) else { return false }
        guard let focus = element(kAXFocusedUIElementAttribute, of: app) else { return false }
        let field = element("AXEditableAncestor", of: focus) ?? focus
        guard !isCancelled(), isCurrentTarget(credential, app: app, field: field),
              selectedRange(of: field) == credential.utf16Range,
              let value = stringAttribute(kAXValueAttribute, of: field),
              InsertionSafety.canReplace(original: credential.transcript, in: value, range: credential.utf16Range),
              pasteboard.changeCount == originalChange else { return false }
        let (staged, ownedChange) = Self.stageClipboard(text, on: pasteboard)
        defer {
            Self.restoreClipboard(snapshot, to: pasteboard, ifChangeCountIs: ownedChange)
        }
        guard staged, !isCancelled(), isCurrentTarget(credential, app: app, field: field),
              selectedRange(of: field) == credential.utf16Range,
              stringAttribute(kAXValueAttribute, of: field) == value,
              pasteboard.changeCount == ownedChange else { return false }
        onWriteIssued()
        let sent = paste.send()
        log.info("Paste: path=\(paste.path, privacy: .public) target=\(credential.pid, privacy: .public) accepted=\(sent, privacy: .public)")
        // A posted paste needs its clipboard through the hold even after Esc.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + InsertionConfirmation.clipboardHold) {
                continuation.resume()
            }
        }
        return sent
    }

    private func pasteAction(for app: AXUIElement, pid: pid_t) -> (path: String, send: () -> Bool)? {
        if let menuBar = element(kAXMenuBarAttribute, of: app) {
            for topLevel in attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement] ?? [] {
                for menu in attribute(kAXChildrenAttribute, of: topLevel) as? [AXUIElement] ?? [] {
                    for item in attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] ?? [] {
                        guard stringAttribute(kAXMenuItemCmdCharAttribute, of: item)?.lowercased() == "v",
                              (attribute(kAXMenuItemCmdModifiersAttribute, of: item) as? Int) == 0,
                              (attribute(kAXEnabledAttribute, of: item) as? Bool) == true else { continue }
                        var actions: CFArray?
                        guard AXUIElementCopyActionNames(item, &actions) == .success,
                              (actions as? [String])?.contains(kAXPressAction) == true else { continue }
                        return ("menu", { AXUIElementPerformAction(item, kAXPressAction as CFString) == .success })
                    }
                }
            }
        }
        guard CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return nil }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        up.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        return ("keyboard", {
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        })
    }

    private func isCurrentTarget(_ credential: InsertionCredential, app: AXUIElement, field: AXUIElement) -> Bool {
        guard credential.pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == credential.pid,
              let focus = element(kAXFocusedUIElementAttribute, of: app), isEditable(focus) else { return false }
        let currentField = element("AXEditableAncestor", of: focus) ?? focus
        return (CFEqual(focus, credential.focus) || CFEqual(currentField, credential.field))
            && CFEqual(currentField, field)
    }

    private func setSelectedRange(_ range: NSRange, of field: AXUIElement) -> Bool {
        var cf = CFRange(location: range.location, length: range.length)
        guard let axRange = AXValueCreate(.cfRange, &cf) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, axRange) == .success
    }

    private func confirmationSample(
        pid: pid_t, focus: AXUIElement, field: AXUIElement, app: AXUIElement,
        placeholderResetText: String? = nil
    ) -> InsertionConfirmation.Sample {
        // The focused child element can be replaced after a paste; the editable
        // ancestor is the stable target. Do not treat that identity change as a
        // focus change.
        _ = focus
        let samePID = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            && pid != ProcessInfo.processInfo.processIdentifier
        guard samePID,
              let current = element(kAXFocusedUIElementAttribute, of: app),
              isEditable(current) else {
            return .init(sameTarget: false, value: nil, cancelled: Task.isCancelled)
        }
        let currentField = element("AXEditableAncestor", of: current) ?? current
        guard CFEqual(field, currentField) else {
            return .init(sameTarget: false, value: nil, cancelled: Task.isCancelled)
        }
        let value = stringAttribute(kAXValueAttribute, of: currentField)
        let selection = (placeholderResetText != nil && value == placeholderResetText)
            ? selectedRange(of: currentField) : nil
        return .init(
            sameTarget: true,
            value: value,
            selection: selection,
            cancelled: Task.isCancelled
        )
    }

    private static func outcome(
        from conclusion: InsertionConfirmation.Conclusion,
        pid: pid_t, focus: AXUIElement, field: AXUIElement, text: String
    ) -> InsertionOutcome {
        switch conclusion {
        case .confirmed(let range):
            .confirmed(InsertionCredential(pid: pid, focus: focus, field: field, transcript: text, utf16Range: range))
        case .submitted(let reason):
            .submitted(reason)
        case .unverified(let reason):
            .unverified(reason)
        case .cancelled:
            .unverified(.failed)
        }
    }

    private static func snapshotClipboard(from pasteboard: NSPasteboard) -> [NSPasteboardItem]? {
        var snapshot: [NSPasteboardItem] = []
        for item in pasteboard.pasteboardItems ?? [] {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    return nil
                }
            }
            snapshot.append(copy)
        }
        return snapshot
    }

    private static func stageClipboard(
        _ text: String, on pasteboard: NSPasteboard,
        write: (NSPasteboard, String) -> Bool = { $0.setString($1, forType: .string) }
    ) -> (staged: Bool, ownedChange: Int) {
        let clearedChange = pasteboard.clearContents()
        let staged = write(pasteboard, text)
        return (staged, clearedChange)
    }

    private static func restoreClipboard(
        _ snapshot: [NSPasteboardItem], to pasteboard: NSPasteboard, ifChangeCountIs ownedChange: Int
    ) {
        guard pasteboard.changeCount == ownedChange else { return }
        pasteboard.clearContents()
        if !snapshot.isEmpty { _ = pasteboard.writeObjects(snapshot) }
    }

    private static func copy(_ text: String, to pasteboard: NSPasteboard) throws {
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

    private func stringAttribute(_ name: String, of element: AXUIElement) -> String? {
        attribute(name, of: element) as? String
    }

    private func selectedRange(of element: AXUIElement) -> NSRange? {
        guard let value = attribute(kAXSelectedTextRangeAttribute, of: element),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), .cfRange, &range),
              range.location >= 0, range.length >= 0,
              range.location <= Int.max - max(range.length, 0) else { return nil }
        return NSRange(location: range.location, length: range.length)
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
        let caret = NSRange(location: 2, length: 0)
        var reads = 0
        let baseline = try await readInsertionBaseline {
            reads += 1
            return (reads == 1 ? nil : "原文", caret, false)
        }
        guard baseline.value == "原文", baseline.selection == caret, !baseline.hasPlaceholderBaseline, reads == 2 else {
            throw AudioInputError("An unreadable insertion baseline should be sampled once more before pasting.")
        }

        // Pre-write placeholder evidence must distinguish empty rich-text placeholders from real drafts.
        guard hasPlaceholderBaseline(valueBefore: "问问 Gemini\n", selection: NSRange(location: 9, length: 0),
                                     placeholder: { nil }, domClasses: { ["ql-editor", "ql-blank"] }),
              hasPlaceholderBaseline(valueBefore: "请输入内容", selection: NSRange(location: 5, length: 0),
                                     placeholder: { "请输入内容" }, domClasses: { [] }),
              hasPlaceholderBaseline(valueBefore: "\n", selection: NSRange(location: 1, length: 0),
                                     placeholder: { nil }, domClasses: { [] }),
              !hasPlaceholderBaseline(valueBefore: "保留这段草稿", selection: NSRange(location: 2, length: 0),
                                      placeholder: { "问问 Gemini" }, domClasses: { ["ql-editor"] }) else {
            throw AudioInputError("Placeholder baseline evidence misclassified a placeholder or real draft.")
        }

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
        let outcome = try await Self().insert(transcript, frontmostPID: nil, pasteboard: pasteboard)
        guard pasteboard.string(forType: .string) == transcript else {
            throw AudioInputError("Dictation did not copy the transcript when no input was focused.")
        }
        guard case .copiedToClipboard = outcome else {
            throw AudioInputError("A clipboard-only insertion must not be treated as a confirmed replacement target.")
        }

        // Clipboard restore ownership: failed staging after an external write must not overwrite the external write.
        try copy("旧内容", to: pasteboard)
        guard let preserved = snapshotClipboard(from: pasteboard) else {
            throw AudioInputError("Could not snapshot clipboard for ownership check.")
        }
        let externalOverwrite = stageClipboard("临时文本", on: pasteboard) { board, _ in
            board.clearContents()
            _ = board.setString("外部新内容", forType: .string)
            return false
        }
        restoreClipboard(preserved, to: pasteboard, ifChangeCountIs: externalOverwrite.ownedChange)
        guard !externalOverwrite.staged, pasteboard.string(forType: .string) == "外部新内容" else {
            throw AudioInputError("Failed clipboard staging must not overwrite a newer external clipboard write.")
        }

        // Failed staging without an external write must still restore the original snapshot.
        try copy("旧内容", to: pasteboard)
        guard let preservedLocalFailure = snapshotClipboard(from: pasteboard) else {
            throw AudioInputError("Could not snapshot clipboard for local failure check.")
        }
        let localFailure = stageClipboard("临时文本", on: pasteboard) { _, _ in false }
        restoreClipboard(preservedLocalFailure, to: pasteboard, ifChangeCountIs: localFailure.ownedChange)
        guard !localFailure.staged, pasteboard.string(forType: .string) == "旧内容" else {
            throw AudioInputError("Failed clipboard staging without external changes did not restore the snapshot.")
        }

        // Successful staging followed immediately by an external write before stageClipboard returns
        // must still recognize ownership loss and preserve the external write.
        try copy("旧内容", to: pasteboard)
        guard let preservedRaceOnSuccess = snapshotClipboard(from: pasteboard) else {
            throw AudioInputError("Could not snapshot clipboard for post-write race check.")
        }
        let externalAfterWrite = stageClipboard("临时文本", on: pasteboard) { board, value in
            let ok = board.setString(value, forType: .string)
            board.clearContents()
            _ = board.setString("用户刚复制", forType: .string)
            return ok
        }
        restoreClipboard(preservedRaceOnSuccess, to: pasteboard, ifChangeCountIs: externalAfterWrite.ownedChange)
        guard externalAfterWrite.staged,
              pasteboard.changeCount != externalAfterWrite.ownedChange,
              pasteboard.string(forType: .string) == "用户刚复制" else {
            throw AudioInputError("Successful staging raced by an external clipboard write must not claim the external version.")
        }

        // Successful staging must keep the cleared generation when unchanged, restore it,
        // and preserve external writes when changed later.
        try copy("旧内容", to: pasteboard)
        guard let preservedSuccess = snapshotClipboard(from: pasteboard) else {
            throw AudioInputError("Could not snapshot clipboard for success restore check.")
        }
        let stagedOK = stageClipboard("临时文本", on: pasteboard)
        guard stagedOK.staged, pasteboard.changeCount == stagedOK.ownedChange,
              pasteboard.string(forType: .string) == "临时文本" else {
            throw AudioInputError("Clipboard staging did not keep its cleared changeCount or write the temporary text.")
        }
        restoreClipboard(preservedSuccess, to: pasteboard, ifChangeCountIs: stagedOK.ownedChange)
        guard pasteboard.string(forType: .string) == "旧内容" else {
            throw AudioInputError("Clipboard restore did not restore the original snapshot.")
        }

        guard let preservedAfterExternal = snapshotClipboard(from: pasteboard) else {
            throw AudioInputError("Could not snapshot clipboard for post-stage external write check.")
        }
        let stagedThenExternal = stageClipboard("临时文本", on: pasteboard)
        try copy("用户复制", to: pasteboard)
        restoreClipboard(preservedAfterExternal, to: pasteboard, ifChangeCountIs: stagedThenExternal.ownedChange)
        guard stagedThenExternal.staged, pasteboard.string(forType: .string) == "用户复制" else {
            throw AudioInputError("Clipboard restore overwrote content written by another app after staging.")
        }

        try await InsertionConfirmation.selfCheck()
    }
}
