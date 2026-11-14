import ApplicationServices
import Foundation

enum InsertionSubmitReason: String, Equatable {
    case unreadableTarget = "unreadable-target"
    case confirmationTimeout = "confirmation-timeout"
}

enum InsertionUnverifiedReason: String, Equatable {
    case focusChanged = "focus-changed"
    case valueDiverged = "value-diverged"
    case valueUnchanged = "value-unchanged"
    case failed = "failed"
}

enum InsertionOutcome {
    case confirmed(InsertionCredential)
    case copiedToClipboard
    case submitted(InsertionSubmitReason)
    case unverified(InsertionUnverifiedReason)
}

struct InsertionCredential {
    let pid: pid_t
    let focus: AXUIElement
    let field: AXUIElement
    let transcript: String
    let utf16Range: NSRange
}

enum ReplacementSubmitReason: String, Equatable {
    case unreadableTarget = "unreadable-target"
    case confirmationTimeout = "confirmation-timeout"
    case focusChanged = "focus-changed"
    case valueDiverged = "value-diverged"
}

enum ReplacementFailure: Equatable {
    case notSafe
    case selectionFailed
    case textWriteFailed(restored: Bool)
    case unverified

    var logCode: String {
        switch self {
        case .notSafe: "not-safe"
        case .selectionFailed: "selection-failed"
        case .textWriteFailed(let restored): "text-write-failed restored=\(restored ? "true" : "false")"
        case .unverified: "unverified"
        }
    }
}

enum ReplacementOutcome: Equatable {
    case replaced
    case replacedCursorUncollapsed
    case replacedByPaste
    case replacedByPasteCursorUncollapsed
    case submitted(ReplacementSubmitReason)
    case failed(ReplacementFailure)

    var didReplace: Bool {
        switch self {
        case .replaced, .replacedCursorUncollapsed, .replacedByPaste, .replacedByPasteCursorUncollapsed: true
        case .submitted, .failed: false
        }
    }

    var logCode: String {
        switch self {
        case .replaced: "replaced"
        case .replacedCursorUncollapsed: "replaced-cursor-uncollapsed"
        case .replacedByPaste: "replaced-by-paste"
        case .replacedByPasteCursorUncollapsed: "replaced-by-paste-cursor-uncollapsed"
        case .submitted(let reason): "submitted reason=\(reason.rawValue)"
        case .failed(let reason): "degraded reason=\(reason.logCode)"
        }
    }
}

enum ReplacementWritePath: String, Equatable {
    case axSelectedText = "ax-selected-text"
    case directedPaste = "directed-paste"
    case axThenDirectedPaste = "ax-then-directed-paste"
}

struct ReplacementResult: Equatable {
    var outcome: ReplacementOutcome
    var path: ReplacementWritePath
    var fallbackReason: String?
    var confirmation: String?

    var didReplace: Bool { outcome.didReplace }

    var logCode: String {
        var parts = ["path=\(path.rawValue)"]
        if let fallbackReason { parts.append("fallback=\(fallbackReason)") }
        if let confirmation { parts.append("confirmation=\(confirmation)") }
        parts.append(outcome.logCode)
        return parts.joined(separator: " ")
    }
}

enum InsertionSafety {
    struct ReplacementTarget {
        var sameTarget: () -> Bool
        var currentValue: () -> String?
        var currentSelection: () -> NSRange?
        var setSelection: (NSRange) -> Bool
        var setSelectedText: (String) -> Bool
        var pasteSelectedText: ((String) async -> Bool)? = nil
    }

    /// Splits selection and text writes. A failed text write tries to restore the
    /// previous selection only on the same target. Unverified writes are not
    /// hidden by collapsing the selection.
    /// Accessibility set of selected text is not treated as proof by itself.
    /// Success still requires a same-target readback of the expected UTF-16 range.
    @MainActor
    static func replace(
        original: String, replacement: String, range: NSRange, target: ReplacementTarget,
        deadline: TimeInterval = InsertionConfirmation.deadline,
        interval: TimeInterval = InsertionConfirmation.interval,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        isCancelled: @escaping () -> Bool = { Task.isCancelled }
    ) async -> ReplacementResult {
        let trimmed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !original.isEmpty, target.sameTarget(),
              let value = target.currentValue(),
              canReplace(original: original, in: value, range: range) else {
            return ReplacementResult(outcome: .failed(.notSafe), path: .axSelectedText)
        }
        let previousSelection = target.currentSelection()
        guard target.setSelection(range) else {
            return ReplacementResult(outcome: .failed(.selectionFailed), path: .axSelectedText)
        }
        guard target.sameTarget() else {
            return ReplacementResult(outcome: .failed(.textWriteFailed(restored: false)), path: .axSelectedText)
        }
        guard target.setSelectedText(trimmed) else {
            let restored = restoreOperationSelection(
                previous: previousSelection, operatedRange: range, valueBefore: value, target: target
            )
            return ReplacementResult(outcome: .failed(.textWriteFailed(restored: restored)), path: .axSelectedText)
        }
        let conclusion = await InsertionConfirmation.confirm(
            inserted: trimmed, valueBefore: value, selection: range,
            deadline: deadline, interval: interval, clipboardHold: interval,
            now: now, sleep: sleep,
            sample: {
                InsertionConfirmation.Sample(
                    sameTarget: target.sameTarget(),
                    value: target.currentValue(),
                    cancelled: isCancelled()
                )
            }
        )
        if canFallbackToDirectedPaste(
            conclusion, original: original, valueBefore: value, range: range,
            target: target, isCancelled: isCancelled
        ) {
            return await pasteAfterUnchangedAxWrite(
                original: original, trimmed: trimmed, range: range, valueBefore: value,
                previousSelection: previousSelection, target: target, deadline: deadline,
                interval: interval, now: now, sleep: sleep, isCancelled: isCancelled
            )
        }
        return finishReplacement(
            conclusion, paste: false, path: .axSelectedText, fallbackReason: nil,
            previousSelection: previousSelection, operatedRange: range, valueBefore: value, target: target
        )
    }

    /// Directed paste into a previously confirmed range when AX SelectedText is
    /// not writable. Success still requires a same-target readback.
    @MainActor
    static func replaceByPaste(
        original: String, replacement: String, range: NSRange, target: ReplacementTarget,
        deadline: TimeInterval = InsertionConfirmation.deadline,
        interval: TimeInterval = InsertionConfirmation.interval,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        isCancelled: @escaping () -> Bool = { Task.isCancelled }
    ) async -> ReplacementResult {
        let trimmed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !original.isEmpty, target.sameTarget(),
              let value = target.currentValue(),
              canReplace(original: original, in: value, range: range) else {
            return ReplacementResult(outcome: .failed(.notSafe), path: .directedPaste)
        }
        let previousSelection = target.currentSelection()
        guard target.setSelection(range) else {
            return ReplacementResult(outcome: .failed(.selectionFailed), path: .directedPaste)
        }
        guard target.sameTarget() else {
            return ReplacementResult(outcome: .failed(.textWriteFailed(restored: false)), path: .directedPaste)
        }
        guard let paste = target.pasteSelectedText else {
            return ReplacementResult(outcome: .failed(.notSafe), path: .directedPaste)
        }
        let pasted = await paste(trimmed)
        guard pasted else {
            let restored = restoreOperationSelection(
                previous: previousSelection, operatedRange: range, valueBefore: value, target: target
            )
            return ReplacementResult(outcome: .failed(.textWriteFailed(restored: restored)), path: .directedPaste)
        }
        let conclusion = await InsertionConfirmation.confirm(
            inserted: trimmed, valueBefore: value, selection: range,
            deadline: deadline, interval: interval, clipboardHold: interval,
            now: now, sleep: sleep,
            sample: {
                InsertionConfirmation.Sample(
                    sameTarget: target.sameTarget(),
                    value: target.currentValue(),
                    cancelled: isCancelled()
                )
            }
        )
        return finishReplacement(
            conclusion, paste: true, path: .directedPaste, fallbackReason: nil,
            previousSelection: previousSelection, operatedRange: range, valueBefore: value, target: target
        )
    }

    /// Fallback only after a direct AX write reported success, the confirmation
    /// window saw a stable unchanged readable value, and the target, original
    /// range, and surrounding text are still the pre-write snapshot. A confirmed,
    /// diverged, unreadable, cancelled, or focus-changed result must not paste.
    private static func canFallbackToDirectedPaste(
        _ conclusion: InsertionConfirmation.Conclusion, original: String, valueBefore: String,
        range: NSRange, target: ReplacementTarget, isCancelled: () -> Bool
    ) -> Bool {
        guard target.pasteSelectedText != nil, !isCancelled() else { return false }
        guard case .unverified(.valueUnchanged) = conclusion else { return false }
        guard target.sameTarget(), let value = target.currentValue(), value == valueBefore,
              canReplace(original: original, in: value, range: range),
              target.currentSelection() == range else { return false }
        return true
    }

    @MainActor
    private static func pasteAfterUnchangedAxWrite(
        original: String, trimmed: String, range: NSRange, valueBefore: String,
        previousSelection: NSRange?, target: ReplacementTarget, deadline: TimeInterval,
        interval: TimeInterval, now: @escaping () -> TimeInterval,
        sleep: @escaping (TimeInterval) async -> Void, isCancelled: @escaping () -> Bool
    ) async -> ReplacementResult {
        let fallback = "ax-success-value-unchanged"
        func abort(_ outcome: ReplacementOutcome, confirmation: String? = "value-unchanged") -> ReplacementResult {
            _ = restoreOperationSelection(
                previous: previousSelection, operatedRange: range, valueBefore: valueBefore, target: target
            )
            return ReplacementResult(
                outcome: outcome, path: .axSelectedText, fallbackReason: nil, confirmation: confirmation
            )
        }
        guard !isCancelled(), target.sameTarget(),
              let value = target.currentValue(), value == valueBefore,
              canReplace(original: original, in: value, range: range),
              target.currentSelection() == range else {
            return abort(.failed(.unverified))
        }
        guard target.setSelection(range) else { return abort(.failed(.selectionFailed), confirmation: "value-unchanged") }
        guard target.sameTarget(), !isCancelled(), let paste = target.pasteSelectedText else {
            return abort(.failed(.unverified))
        }
        let pasted = await paste(trimmed)
        guard pasted else {
            let restored = restoreOperationSelection(
                previous: previousSelection, operatedRange: range, valueBefore: valueBefore, target: target
            )
            return ReplacementResult(
                outcome: .failed(.textWriteFailed(restored: restored)),
                path: .axThenDirectedPaste,
                fallbackReason: fallback,
                confirmation: nil
            )
        }
        let conclusion = await InsertionConfirmation.confirm(
            inserted: trimmed, valueBefore: valueBefore, selection: range,
            deadline: deadline, interval: interval, clipboardHold: interval,
            now: now, sleep: sleep,
            sample: {
                InsertionConfirmation.Sample(
                    sameTarget: target.sameTarget(),
                    value: target.currentValue(),
                    cancelled: isCancelled()
                )
            }
        )
        return finishReplacement(
            conclusion, paste: true, path: .axThenDirectedPaste, fallbackReason: fallback,
            previousSelection: previousSelection, operatedRange: range, valueBefore: valueBefore, target: target
        )
    }

    /// Restore only on the same target, when the current selection still belongs
    /// to this operation and the field value still matches the pre-write snapshot.
    /// Do not overwrite a later user selection or edit, and do not collapse blindly.
    private static func restoreOperationSelection(
        previous: NSRange?, operatedRange: NSRange, valueBefore: String, target: ReplacementTarget
    ) -> Bool {
        guard target.sameTarget(), let previous, let current = target.currentSelection(),
              current == operatedRange,
              let value = target.currentValue(), value == valueBefore else { return false }
        return target.setSelection(previous)
    }

    private static func confirmationCode(_ conclusion: InsertionConfirmation.Conclusion) -> String {
        switch conclusion {
        case .confirmed: "confirmed"
        case .submitted(let reason): reason.rawValue
        case .unverified(let reason): reason.rawValue
        case .cancelled: "cancelled"
        }
    }

    @MainActor
    private static func finishReplacement(
        _ conclusion: InsertionConfirmation.Conclusion, paste: Bool, path: ReplacementWritePath,
        fallbackReason: String?, previousSelection: NSRange?, operatedRange: NSRange,
        valueBefore: String, target: ReplacementTarget
    ) -> ReplacementResult {
        let outcome = concludeReplacement(conclusion, paste: paste, target: target)
        if case .failed(.unverified) = outcome, fallbackReason != nil {
            _ = restoreOperationSelection(
                previous: previousSelection, operatedRange: operatedRange,
                valueBefore: valueBefore, target: target
            )
        }
        return ReplacementResult(
            outcome: outcome, path: path, fallbackReason: fallbackReason,
            confirmation: confirmationCode(conclusion)
        )
    }

    /// A write that already happened is confirmed only when the expected range
    /// can be read back. Caret collapse is separate and does not un-confirm text.
    private static func concludeReplacement(
        _ conclusion: InsertionConfirmation.Conclusion, paste: Bool, target: ReplacementTarget
    ) -> ReplacementOutcome {
        switch conclusion {
        case .confirmed(let updatedRange):
            let caret = NSRange(location: NSMaxRange(updatedRange), length: 0)
            if target.sameTarget(), target.setSelection(caret) {
                return paste ? .replacedByPaste : .replaced
            }
            return paste ? .replacedByPasteCursorUncollapsed : .replacedCursorUncollapsed
        case .submitted(let reason):
            switch reason {
            case .unreadableTarget: return .submitted(.unreadableTarget)
            case .confirmationTimeout: return .submitted(.confirmationTimeout)
            }
        case .unverified(let reason):
            switch reason {
            case .focusChanged: return .submitted(.focusChanged)
            case .valueDiverged: return .submitted(.valueDiverged)
            case .valueUnchanged, .failed: return .failed(.unverified)
            }
        case .cancelled:
            return .failed(.unverified)
        }
    }

    static func utf16Length(_ text: String) -> Int {
        (text as NSString).length
    }

    /// Accessibility selected-text ranges use UTF-16 units, not Swift characters.
    static func applyingInsertion(to value: String, selection: NSRange, inserted: String) -> (value: String, range: NSRange)? {
        let ns = value as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= ns.length else { return nil }
        let updated = ns.replacingCharacters(in: selection, with: inserted)
        return (updated, NSRange(location: selection.location, length: utf16Length(inserted)))
    }

    static func text(in value: String, range: NSRange) -> String? {
        let ns = value as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length else { return nil }
        return ns.substring(with: range)
    }

    static func canReplace(original transcript: String, in value: String, range: NSRange) -> Bool {
        !transcript.isEmpty && text(in: value, range: range) == transcript
    }

    @MainActor
    static func selfCheck() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(message) }
        }

        try expect(utf16Length("你好"), 2, "CJK UTF-16 length was incorrect.")
        try expect(utf16Length("🎉"), 2, "Emoji UTF-16 length was incorrect.")
        try expect(utf16Length("A🎉你好"), 5, "Mixed UTF-16 length was incorrect.")

        guard let inserted = applyingInsertion(to: "你好世界", selection: NSRange(location: 2, length: 0), inserted: "🎉") else {
            throw AudioInputError("Could not apply an emoji insertion.")
        }
        try expect(inserted.value, "你好🎉世界", "Emoji insertion did not produce the expected string.")
        try expect(inserted.range, NSRange(location: 2, length: 2), "Emoji insertion range was not UTF-16 based.")
        guard canReplace(original: "🎉", in: inserted.value, range: inserted.range),
              text(in: inserted.value, range: NSRange(location: 0, length: 2)) == "你好" else {
            throw AudioInputError("Could not read back the emoji insertion range.")
        }

        guard let replaced = applyingInsertion(to: "选中部分", selection: NSRange(location: 2, length: 2), inserted: "🎉") else {
            throw AudioInputError("Could not replace an existing UTF-16 selection.")
        }
        try expect(replaced.value, "选中🎉", "Replacing a selection produced the wrong string.")
        try expect(canReplace(original: "🎉", in: replaced.value, range: replaced.range), true,
                   "Confirmed range should still match after a selection replacement.")

        let edited = "你好🎉世界！"
        try expect(canReplace(original: "🎉", in: edited, range: inserted.range), true,
                   "A later edit outside the inserted range should still be replaceable.")
        try expect(canReplace(original: "🎉", in: "你好世界", range: inserted.range), false,
                   "A shifted or edited insertion should not be treated as replaceable.")
        try expect(canReplace(original: "🎉", in: edited, range: NSRange(location: 0, length: 2)), false,
                   "A range covering different text should not be replaceable.")
        try expect(canReplace(original: "", in: "你好", range: NSRange(location: 0, length: 0)), false,
                   "An empty original transcript should not authorize a replacement.")
        try expect(applyingInsertion(to: "ab", selection: NSRange(location: 1, length: 3), inserted: "x") == nil, true,
                   "An out-of-bounds selection should be rejected.")
        try expect(text(in: "🎉", range: NSRange(location: 1, length: 2)) == nil, true,
                   "A mid-scalar UTF-16 range should be rejected when it exceeds the string.")

        try await checkReplacementSequence()
        try await checkAxNoOpPasteFallback()
    }

    @MainActor
    static func selfCheckDirectedPaste() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(message) }
        }
        var time = 0.0
        let now = { time }
        let sleep: (TimeInterval) async -> Void = { time += $0 }
        let start = NSRange(location: 2, length: 2)
        let field = MockField(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))

        let pasted = await replaceByPaste(original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true), now: now, sleep: sleep)
        try expect(pasted.outcome, .replacedByPaste, "A verified directed paste should succeed.")
        try expect(field.value, "你好👍世界", "Directed paste should write the new text into the confirmed range.")
        try expect(field.selection, NSRange(location: 4, length: 0), "The caret should collapse after a verified paste.")
        try expect(field.operations, ["read", "select", "paste", "read", "collapse"],
                   "Directed paste should select, paste, verify, then collapse.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowPaste = false
        let failed = await replaceByPaste(original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true), now: now, sleep: sleep)
        try expect(failed.outcome, .failed(.textWriteFailed(restored: true)), "A failed paste should try to restore the selection.")
        try expect(field.value, "你好🎉世界", "A failed paste must keep the original text.")
        try expect(field.operations.contains("write"), false, "AX SelectedText must not be used on the paste path.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        let unsafe = await replaceByPaste(original: "别处", replacement: "👍", range: start, target: field.target(usePaste: true), now: now, sleep: sleep)
        try expect(unsafe.outcome, .failed(.notSafe), "An unconfirmed range must not start a directed paste.")
        try expect(field.operations, ["read"], "An unsafe paste must not set a selection or change the clipboard.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        let unverified = await replaceByPaste(original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true), now: now, sleep: sleep)
        try expect(unverified.outcome, .failed(.unverified), "An unverified paste must not be reported as replaced.")
        try expect(field.operations.contains("collapse"), false,
                   "An unverified paste must not collapse the selection.")
        try expect(field.operations.filter { $0 == "paste" }.count, 1,
                   "An unverified confirmation must not paste again.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        field.staleReadLimit = 2
        time = 0
        let delayed = await replaceByPaste(original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true), now: now, sleep: sleep)
        try expect(delayed.outcome, .replacedByPaste, "A delayed accessibility readback should still confirm a directed paste.")
        try expect(field.value, "你好👍世界", "Delayed confirmation must keep the already-written replacement.")
        try expect(field.operations.filter { $0 == "paste" }.count, 1,
                   "Delayed confirmation must not paste a second time.")
        try expect(field.operations.filter { $0 == "read" }.count >= 4, true,
                   "Delayed confirmation should poll accessibility rather than decide from a single stale read.")
    }

    @MainActor
    private static func checkReplacementSequence() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(message) }
        }

        // Mock field: these cases do not exercise a live accessibility client.
        var time = 0.0
        let now = { time }
        let sleep: (TimeInterval) async -> Void = { time += $0 }
        let start = NSRange(location: 2, length: 2)
        let field = MockField(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))

        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .replaced, "A verified emoji replacement should succeed.")
        try expect(field.value, "你好👍世界", "The mock field should contain the new emoji after a successful replace.")
        try expect(field.selection, NSRange(location: 4, length: 0),
                   "The caret should collapse to the UTF-16 end of the new text.")
        try expect(field.operations, ["read", "select", "write", "read", "collapse"],
                   "A successful replace should set the range, write, verify, then collapse the caret.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        try expect((await replace(original: "🎉", replacement: "A", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .replaced, "A shorter UTF-16 replacement should succeed.")
        try expect(field.value, "你好A世界", "Replacing a two-unit scalar with one unit produced the wrong string.")
        try expect(field.selection, NSRange(location: 3, length: 0),
                   "The caret should use the UTF-16 end after a shorter replacement.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowSelect = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.selectionFailed), "A failed selection write should not continue.")
        try expect(field.value, "你好🎉世界", "A failed selection must not change the original text.")
        try expect(field.operations.contains("write"), false, "Text must not be written after a selection failure.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowWrite = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: true)), "A failed text write should try to restore the selection.")
        try expect(field.value, "你好🎉世界", "A failed text write must keep the original text.")
        try expect(field.selection, NSRange(location: 6, length: 0), "The original selection should be restored.")
        try expect(field.operations, ["read", "select", "write", "read", "restore"],
                   "A failed text write should restore the previous selection on the same target.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowWrite = false
        field.allowRestore = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: false)), "A failed restore should be reported, not treated as success.")
        try expect(field.value, "你好🎉世界", "A failed text write must still keep the original text.")
        try expect(field.selection, start, "If restore fails, the replacement selection may remain.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.unverified), "A value that cannot be verified must not be reported as replaced.")
        try expect(field.operations.contains("collapse"), false,
                   "An unverified write must not collapse the selection to hide a failed replacement.")
        try expect(field.operations.filter { $0 == "write" }.count, 1,
                   "An unverified confirmation must not write again.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        field.staleReadLimit = 2
        time = 0
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .replaced, "A delayed accessibility readback should still confirm an AX replacement.")
        try expect(field.value, "你好👍世界", "Delayed confirmation must keep the already-written replacement.")
        try expect(field.operations.filter { $0 == "write" }.count, 1,
                   "Delayed confirmation must not write a second time.")
        try expect(field.operations.contains("collapse"), true,
                   "A confirmed write should still collapse the caret.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.unreadAfterWrite = true
        time = 0
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .submitted(.confirmationTimeout),
                   "A write that cannot be read back must be submitted, not claimed as replaced.")
        try expect(field.value, "你好👍世界", "An unreadable confirmation must not undo the already-issued write.")
        try expect(field.operations.contains("collapse"), false,
                   "An unconfirmed write must not collapse the caret as if it were verified.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowCollapse = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .replacedCursorUncollapsed, "A verified write with a failed caret collapse is still a replacement.")
        try expect(field.value, "你好👍世界", "The new text should remain after a caret collapse failure.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        try expect((await replace(original: "别处", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.notSafe), "An unconfirmed range should not start a replacement.")
        try expect(field.operations, ["read"], "An unsafe replace must not set a selection or write text.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.sameTarget = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.notSafe), "A replacement must not start when the target is no longer focused.")
        try expect(field.value, "你好🎉世界", "A changed focus must not be written or restored onto.")
        try expect(field.operations.contains("select") || field.operations.contains("write") || field.operations.contains("restore"),
                   false, "A changed focus must not be written or restored onto.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.dropTargetAfterSelect = true
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: false)), "A focus change after selection must not write or restore on the new target.")
        try expect(field.value, "你好🎉世界", "A focus change after selection must keep the original text.")
        try expect(field.operations, ["read", "select"], "Text must not be written or restored after the target changes.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowWrite = false
        field.dropTargetOnWrite = true
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: false)), "A focus change during a failed write must not restore onto the new target.")
        try expect(field.value, "你好🎉世界", "A failed write after a focus change must keep the original text.")
        try expect(field.operations, ["read", "select", "write"], "A new focus must not receive a selection restore.")
    }

    @MainActor
    private static func checkAxNoOpPasteFallback() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(message) }
        }
        var time = 0.0
        let now = { time }
        let sleep: (TimeInterval) async -> Void = { time += $0 }
        let start = NSRange(location: 2, length: 2)
        let field = MockField(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))

        field.writeIsNoOp = true
        time = 0
        let fallback = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(fallback.outcome, .replacedByPaste,
                   "An AX success that leaves the original text unchanged should fall back to one directed paste.")
        try expect(fallback.path, .axThenDirectedPaste, "The public log path should record the AX-then-paste fallback.")
        try expect(fallback.fallbackReason, "ax-success-value-unchanged",
                   "The public log should record why the directed paste ran.")
        try expect(fallback.confirmation, "confirmed", "A successful fallback must still confirm the paste.")
        try expect(field.value, "你好👍世界", "The fallback paste should replace the still-selected original range.")
        try expect(field.selection, NSRange(location: 4, length: 0),
                   "The caret should collapse after a confirmed fallback paste.")
        try expect(field.operations.filter { $0 == "write" }.count, 1, "The no-op AX write should happen once.")
        try expect(field.operations.filter { $0 == "paste" }.count, 1, "Fallback should paste exactly once.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        field.staleReadLimit = 2
        time = 0
        let delayed = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(delayed.outcome, .replaced,
                   "A delayed AX confirmation should be treated as success without a second write.")
        try expect(delayed.path, .axSelectedText, "Delayed confirmation must stay on the AX path.")
        try expect(delayed.fallbackReason, nil, "A confirmed AX write must not start a paste fallback.")
        try expect(field.value, "你好👍世界", "Delayed confirmation must keep the already-written replacement.")
        try expect(field.operations.filter { $0 == "write" }.count, 1, "Delayed AX confirmation must not write again.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0,
                   "Delayed AX confirmation must not paste on top of the write.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        field.dropTargetAfterWrite = true
        time = 0
        let lostFocus = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(lostFocus.outcome, .submitted(.focusChanged),
                   "A focus change after the AX write must be reported, not retried.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0, "A focus change must not start a directed paste.")
        try expect(field.value, "你好🎉世界", "A focus change must not paste or restore onto the new target.")
        try expect(field.operations.contains("restore"), false, "A new focus must not receive a selection restore.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        field.divergeAfterWrite = "你好🎉世界！"
        time = 0
        let edited = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(edited.outcome, .submitted(.valueDiverged),
                   "A user edit after the AX write must not be retried or claimed as replaced.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0, "A user edit must not start a directed paste.")
        try expect(field.value, "你好🎉世界！", "A user edit must be left untouched.")
        try expect(field.operations.contains("restore"), false, "A user edit must not have its selection overwritten.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        field.partialChangeAfterWrite = "你好X世界"
        time = 0
        let partial = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(partial.outcome, .submitted(.valueDiverged),
                   "A partial change of the original range must not be retried or claimed as replaced.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0, "A partial change must not start a directed paste.")
        try expect(field.value, "你好X世界", "A partial change must be left untouched.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        field.cancelAfterWrite = true
        time = 0
        let cancelled = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep,
            isCancelled: { field.cancelled }
        )
        try expect(cancelled.outcome, .failed(.unverified),
                   "A cancelled replacement must not be reported as success.")
        try expect(cancelled.confirmation, "cancelled", "Cancellation should be visible in the public confirmation reason.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0, "Cancellation must not start a directed paste.")
        try expect(field.value, "你好🎉世界", "A cancelled replacement must keep the original text.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        field.allowPaste = false
        time = 0
        let pasteFailed = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(pasteFailed.outcome, .failed(.textWriteFailed(restored: true)),
                   "A failed fallback paste should try to restore the pre-replacement selection.")
        try expect(field.value, "你好🎉世界", "A failed fallback paste must keep the original text.")
        try expect(field.selection, NSRange(location: 6, length: 0),
                   "The original caret should be restored when the fallback paste fails on the same target.")
        try expect(field.operations.contains("restore"), true,
                   "A failed fallback paste should restore the selection that belonged to this operation.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        field.moveSelectionAfterWrite = NSRange(location: 0, length: 0)
        time = 0
        let userSelection = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(userSelection.outcome, .failed(.unverified),
                   "A later user selection must not be overwritten by a restore or a fallback paste.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0,
                   "A later user selection must not be taken back for a directed paste.")
        try expect(field.selection, NSRange(location: 0, length: 0),
                   "The user's later selection must remain when restore is unsafe.")
        try expect(field.operations.contains("restore"), false,
                   "A later user selection must not be replaced with the previous caret.")
        try expect(field.value, "你好🎉世界", "The original text must stay when restore is skipped.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.unreadAfterWrite = true
        field.writeIsNoOp = true
        time = 0
        let unreadable = await replace(
            original: "🎉", replacement: "👍", range: start,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(unreadable.outcome, .submitted(.confirmationTimeout),
                   "An unreadable field after the AX write must not be retried or claimed as replaced.")
        try expect(field.operations.filter { $0 == "paste" }.count, 0,
                   "An unreadable confirmation must not start a directed paste.")
        try expect(unreadable.didReplace, false, "An unconfirmed write must not be reported as success.")
    }
}

/// Injectable stand-in for an accessibility text field. Not a live AX client.
private final class MockField {
    var value: String
    var selection: NSRange
    var operations: [String] = []
    var sameTarget = true
    var allowSelect = true
    var allowWrite = true
    var allowRestore = true
    var allowCollapse = true
    var staleReadAfterWrite = false
    var staleReadLimit: Int?
    var unreadAfterWrite = false
    private var staleReads = 0
    var dropTargetAfterSelect = false
    var dropTargetOnWrite = false
    var dropTargetAfterWrite = false
    var allowPaste = true
    var writeIsNoOp = false
    var divergeAfterWrite: String?
    var partialChangeAfterWrite: String?
    var moveSelectionAfterWrite: NSRange?
    var cancelAfterWrite = false
    var cancelled = false
    private var wrote = false
    private var writeFailed = false
    private var initialSelection: NSRange

    init(value: String, selection: NSRange) {
        self.value = value
        self.selection = selection
        self.initialSelection = selection
    }

    func reset(value: String, selection: NSRange) {
        self.value = value
        self.selection = selection
        self.initialSelection = selection
        operations = []
        sameTarget = true
        allowSelect = true
        allowWrite = true
        allowRestore = true
        allowCollapse = true
        staleReadAfterWrite = false
        staleReadLimit = nil
        unreadAfterWrite = false
        staleReads = 0
        dropTargetAfterSelect = false
        dropTargetOnWrite = false
        dropTargetAfterWrite = false
        allowPaste = true
        writeIsNoOp = false
        divergeAfterWrite = nil
        partialChangeAfterWrite = nil
        moveSelectionAfterWrite = nil
        cancelAfterWrite = false
        cancelled = false
        wrote = false
        writeFailed = false
    }

    func target(usePaste: Bool = false) -> InsertionSafety.ReplacementTarget {
        InsertionSafety.ReplacementTarget(
            sameTarget: { self.sameTarget },
            currentValue: {
                self.operations.append("read")
                if self.unreadAfterWrite, self.wrote { return nil }
                if self.staleReadAfterWrite, self.wrote {
                    self.staleReads += 1
                    if let limit = self.staleReadLimit, self.staleReads > limit {
                        return self.value
                    }
                    return "你好🎉世界"
                }
                return self.value
            },
            currentSelection: { self.selection },
            setSelection: { range in
                let isRestore = self.writeFailed || range == self.initialSelection
                if isRestore {
                    self.operations.append("restore")
                    guard self.sameTarget, self.allowRestore else { return false }
                    self.selection = range
                    return true
                }
                if range.length == 0 {
                    self.operations.append("collapse")
                    guard self.sameTarget, self.allowCollapse else { return false }
                    self.selection = range
                    return true
                }
                self.operations.append("select")
                guard self.sameTarget, self.allowSelect else { return false }
                self.selection = range
                if self.dropTargetAfterSelect { self.sameTarget = false }
                return true
            },
            setSelectedText: { replacement in
                self.operations.append("write")
                self.wrote = true
                if self.dropTargetOnWrite { self.sameTarget = false }
                guard self.sameTarget, self.allowWrite else {
                    self.writeFailed = true
                    return false
                }
                if self.cancelAfterWrite { self.cancelled = true }
                if let moved = self.moveSelectionAfterWrite { self.selection = moved }
                if let edited = self.divergeAfterWrite ?? self.partialChangeAfterWrite {
                    self.value = edited
                    if self.dropTargetAfterWrite { self.sameTarget = false }
                    return true
                }
                if self.writeIsNoOp {
                    if self.dropTargetAfterWrite { self.sameTarget = false }
                    return true
                }
                let ns = self.value as NSString
                guard NSMaxRange(self.selection) <= ns.length else { return false }
                self.value = ns.replacingCharacters(in: self.selection, with: replacement)
                self.selection = NSRange(location: self.selection.location, length: (replacement as NSString).length)
                if self.dropTargetAfterWrite { self.sameTarget = false }
                return true
            },
            pasteSelectedText: usePaste ? { replacement in
                self.operations.append("paste")
                self.wrote = true
                if self.dropTargetOnWrite { self.sameTarget = false }
                guard self.sameTarget, self.allowPaste else {
                    self.writeFailed = true
                    return false
                }
                let ns = self.value as NSString
                guard NSMaxRange(self.selection) <= ns.length else { return false }
                self.value = ns.replacingCharacters(in: self.selection, with: replacement)
                self.selection = NSRange(location: self.selection.location, length: (replacement as NSString).length)
                return true
            } : nil
        )
    }
}
