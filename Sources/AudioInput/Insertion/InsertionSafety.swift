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

struct InsertionTarget {
    let pid: pid_t
    let field: AXUIElement
}

struct InsertionCredential {
    let target: InsertionTarget
    let transcript: String
    let utf16Range: NSRange
}

enum ReplacementSubmitReason: String, Equatable {
    case unreadableTarget = "unreadable-target"
    case confirmationTimeout = "confirmation-timeout"
    case focusChanged = "focus-changed"
    case valueDiverged = "value-diverged"
    case cancelled
}

enum ReplacementFailure: Equatable {
    case notSafe
    case originalClipboardOnly
    case originalUnconfirmed
    case accessibilityDenied
    case pastePermissionDenied
    case focusChanged
    case targetNotEditable
    case unreadableTarget
    case textChanged
    case selectionFailed
    case selectionUnconfirmed
    case textWriteFailed(restored: Bool)
    case unverified

    var logCode: String { diagnostic.code }
    var message: String { messageText.string }
    var messageText: InterfaceText { diagnostic.message }

    private var diagnostic: (code: String, message: InterfaceText) {
        switch self {
        case .notSafe: ("not-safe", "无法安全定位原文")
        case .originalClipboardOnly: ("original-clipboard-only", "原听写仅复制到剪贴板")
        case .originalUnconfirmed: ("original-unconfirmed", "原听写位置未确认")
        case .accessibilityDenied: ("accessibility-denied", "缺少辅助功能权限")
        case .pastePermissionDenied: ("paste-permission-denied", "缺少模拟粘贴权限")
        case .focusChanged: ("focus-changed", "无法确认原输入框焦点")
        case .targetNotEditable: ("target-not-editable", "原输入框不支持自动编辑")
        case .unreadableTarget: ("unreadable-target", "无法读取原文或位置")
        case .textChanged: ("text-changed", "输入内容或位置已变化")
        case .selectionFailed: ("selection-failed", "无法选中原文")
        case .selectionUnconfirmed: ("selection-unconfirmed", "原文选区未确认")
        case .textWriteFailed(let restored):
            ("text-write-failed restored=\(restored)", "写入请求失败")
        case .unverified: ("unverified", "未读到替换结果")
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
        var canPasteSelectedText: (() -> Bool)? = nil
        var pasteSelectedText: ((String) async -> Bool)? = nil
    }

    /// Splits selection and text writes. A failed text write tries to restore the
    /// previous selection only on the same target. Unverified writes are not
    /// hidden by collapsing the selection.
    /// Both AX writes and directed paste require same-target readback of the expected UTF-16 range.
    @MainActor
    static func replace(
        original: String, replacement: String, range: NSRange, target: ReplacementTarget,
        directedPaste: Bool = false,
        deadline: TimeInterval = InsertionConfirmation.deadline,
        interval: TimeInterval = InsertionConfirmation.interval,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        isCancelled: @escaping () -> Bool = { Task.isCancelled }
    ) async -> ReplacementResult {
        let path: ReplacementWritePath = directedPaste ? .directedPaste : .axSelectedText
        let trimmed = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        let paste = directedPaste ? target.pasteSelectedText : nil
        guard !isCancelled(), !trimmed.isEmpty, !original.isEmpty, trimmed != original, !directedPaste || paste != nil else {
            return ReplacementResult(outcome: .failed(.notSafe), path: path)
        }
        guard target.sameTarget() else {
            return ReplacementResult(outcome: .failed(.focusChanged), path: path)
        }
        guard let value = target.currentValue() else {
            return ReplacementResult(outcome: .failed(.unreadableTarget), path: path)
        }
        guard canReplace(original: original, in: value, range: range) else {
            return ReplacementResult(outcome: .failed(.textChanged), path: path)
        }
        let previousSelection = target.currentSelection()
        guard target.setSelection(range) else {
            return ReplacementResult(outcome: .failed(.selectionFailed), path: path)
        }

        // Some editors apply accessibility selection changes asynchronously.
        let selectionStarted = now()
        var selectionConfirmed = false
        defer {
            if !selectionConfirmed {
                _ = restoreOperationSelection(
                    previous: previousSelection, operatedRange: range, valueBefore: value, target: target
                )
            }
        }
        while true {
            guard !isCancelled() else {
                return ReplacementResult(outcome: .failed(.notSafe), path: path)
            }
            guard target.sameTarget() else {
                return ReplacementResult(outcome: .failed(.focusChanged), path: path)
            }
            guard let currentValue = target.currentValue() else {
                return ReplacementResult(outcome: .failed(.unreadableTarget), path: path)
            }
            guard currentValue == value else {
                return ReplacementResult(outcome: .failed(.textChanged), path: path)
            }
            let selection = target.currentSelection()
            if selection == range {
                selectionConfirmed = true
                break
            }
            let remaining = deadline - (now() - selectionStarted)
            guard remaining > 0, selection == nil || selection == previousSelection else {
                return ReplacementResult(outcome: .failed(.selectionUnconfirmed), path: path)
            }
            await sleep(min(interval, remaining))
        }
        let written: Bool
        if let paste {
            written = await paste(trimmed)
        } else {
            written = target.setSelectedText(trimmed)
        }
        guard written else {
            let restored = restoreOperationSelection(
                previous: previousSelection, operatedRange: range, valueBefore: value, target: target
            )
            return ReplacementResult(outcome: .failed(.textWriteFailed(restored: restored)), path: path)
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
        if !directedPaste, case .unverified(.valueUnchanged) = conclusion,
           target.pasteSelectedText != nil, target.canPasteSelectedText?() ?? true {
            return await pasteAfterUnchangedAxWrite(
                original: original, trimmed: trimmed, range: range, valueBefore: value,
                previousSelection: previousSelection, target: target, deadline: deadline,
                interval: interval, now: now, sleep: sleep, isCancelled: isCancelled
            )
        }
        return finishReplacement(
            conclusion, paste: directedPaste, path: path, fallbackReason: nil,
            previousSelection: previousSelection, operatedRange: range, valueBefore: value, target: target
        )
    }

    /// Fallback only after a direct AX write reported success, the confirmation
    /// window saw a stable unchanged readable value, and the target, original
    /// range, and surrounding text are still the pre-write snapshot. A confirmed,
    /// diverged, unreadable, cancelled, or focus-changed result must not paste.
    @MainActor
    private static func pasteAfterUnchangedAxWrite(
        original: String, trimmed: String, range: NSRange, valueBefore: String,
        previousSelection: NSRange?, target: ReplacementTarget, deadline: TimeInterval,
        interval: TimeInterval, now: @escaping () -> TimeInterval,
        sleep: @escaping (TimeInterval) async -> Void, isCancelled: @escaping () -> Bool
    ) async -> ReplacementResult {
        let fallback = "ax-success-value-unchanged"
        guard !isCancelled(), let paste = target.pasteSelectedText, target.sameTarget(),
              let value = target.currentValue(), value == valueBefore,
              canReplace(original: original, in: value, range: range),
              target.currentSelection() == range else {
            _ = restoreOperationSelection(
                previous: previousSelection, operatedRange: range, valueBefore: valueBefore, target: target
            )
            return ReplacementResult(
                outcome: .failed(.unverified), path: .axSelectedText, confirmation: "value-unchanged"
            )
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
        let outcome = concludeReplacement(conclusion, paste: paste, operatedRange: operatedRange, target: target)
        if case .failed(.unverified) = outcome {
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
        _ conclusion: InsertionConfirmation.Conclusion, paste: Bool, operatedRange: NSRange, target: ReplacementTarget
    ) -> ReplacementOutcome {
        switch conclusion {
        case .confirmed(let updatedRange):
            let caret = NSRange(location: NSMaxRange(updatedRange), length: 0)
            if target.sameTarget(), let current = target.currentSelection(),
               current == caret || ((current == operatedRange || current == updatedRange) && target.setSelection(caret)) {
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
            return .submitted(.cancelled)
        }
    }

    static func utf16Length(_ text: String) -> Int {
        (text as NSString).length
    }

    static func isValidRange(_ range: NSRange, utf16Count: Int) -> Bool {
        range.location >= 0 && range.length >= 0 && range.location <= utf16Count
            && range.length <= utf16Count - range.location
    }

    /// Accessibility selected-text ranges use UTF-16 units, not Swift characters.
    static func applyingInsertion(to value: String, selection: NSRange, inserted: String) -> (value: String, range: NSRange)? {
        let ns = value as NSString
        guard isValidRange(selection, utf16Count: ns.length) else { return nil }
        let updated = ns.replacingCharacters(in: selection, with: inserted)
        return (updated, NSRange(location: selection.location, length: utf16Length(inserted)))
    }

    static func text(in value: String, range: NSRange) -> String? {
        let ns = value as NSString
        guard isValidRange(range, utf16Count: ns.length) else { return nil }
        return ns.substring(with: range)
    }

    static func canReplace(original transcript: String, in value: String, range: NSRange) -> Bool {
        !transcript.isEmpty && text(in: value, range: range) == transcript
    }
}
