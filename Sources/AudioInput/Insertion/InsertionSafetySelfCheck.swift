import Foundation

extension InsertionSafety {
    @MainActor
    static func selfCheck() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(.verbatim(message)) }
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
        for invalid in [
            NSRange(location: 1, length: -1),
            NSRange(location: 0, length: -2),
            NSRange(location: -1, length: 1),
            NSRange(location: Int.max, length: 1),
            NSRange(location: 1, length: Int.max),
            NSRange(location: Int.max - 1, length: 2),
        ] {
            try expect(applyingInsertion(to: "abcd", selection: invalid, inserted: "x") == nil, true,
                       "Negative or overflowing selection range must be rejected.")
            try expect(text(in: "abcd", range: invalid) == nil, true,
                       "Negative or overflowing readback range must be rejected.")
            try expect(canReplace(original: "a", in: "abcd", range: invalid), false,
                       "Negative or overflowing range must not authorize a replacement.")
        }

        try await checkReplacementSequence()
        try await checkAxNoOpPasteFallback()
    }

    @MainActor
    static func selfCheckDirectedPaste() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(.verbatim(message)) }
        }
        var time = 0.0
        let now = { time }
        let sleep: (TimeInterval) async -> Void = { time += $0 }
        let start = NSRange(location: 2, length: 2)
        let field = MockField(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))

        let pasted = await replace(
            original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true),
            directedPaste: true, now: now, sleep: sleep
        )
        try expect(pasted.outcome, .replacedByPaste, "A verified directed paste should succeed.")
        try expect(field.value, "你好👍世界", "Directed paste should write the new text into the confirmed range.")
        try expect(field.selection, NSRange(location: 4, length: 0), "The caret should collapse after a verified paste.")
        try expect(field.operations, ["read", "select", "read", "paste", "read", "collapse"],
                   "Directed paste should recheck the text after setting the selection, then paste and verify.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowPaste = false
        let failed = await replace(
            original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true),
            directedPaste: true, now: now, sleep: sleep
        )
        try expect(failed.outcome, .failed(.textWriteFailed(restored: true)), "A failed paste should try to restore the selection.")
        try expect(field.value, "你好🎉世界", "A failed paste must keep the original text.")
        try expect(field.operations.contains("write"), false, "AX SelectedText must not be used on the paste path.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        let unsafe = await replace(
            original: "别处", replacement: "👍", range: start, target: field.target(usePaste: true),
            directedPaste: true, now: now, sleep: sleep
        )
        try expect(unsafe.outcome, .failed(.textChanged), "An unconfirmed range must not start a directed paste.")
        try expect(field.operations, ["read"], "An unsafe paste must not set a selection or change the clipboard.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        let unverified = await replace(
            original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true),
            directedPaste: true, now: now, sleep: sleep
        )
        try expect(unverified.outcome, .failed(.unverified), "An unverified paste must not be reported as replaced.")
        try expect(field.operations.contains("collapse"), false,
                   "An unverified paste must not collapse the selection.")
        try expect(field.operations.filter { $0 == "paste" }.count, 1,
                   "An unverified confirmation must not paste again.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.staleReadAfterWrite = true
        field.staleReadLimit = 2
        time = 0
        let delayed = await replace(
            original: "🎉", replacement: "👍", range: start, target: field.target(usePaste: true),
            directedPaste: true, now: now, sleep: sleep
        )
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
            guard actual == expected else { throw AudioInputError(.verbatim(message)) }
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
        try expect(field.operations, ["read", "select", "read", "write", "read", "collapse"],
                   "A successful replace should recheck text after setting the range, then write and verify.")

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
        let oldSelection = field.selection
        time = 0
        var delayedSelection = field.target()
        delayedSelection.currentSelection = { time == 0 ? oldSelection : field.selection }
        let confirmedSelection = await replace(
            original: "🎉", replacement: "👍", range: start, target: delayedSelection, now: now, sleep: sleep
        )
        try expect(confirmedSelection.outcome, .replaced, "A delayed selection should still allow replacement.")
        try expect(field.operations, ["read", "select", "read", "read", "write", "read", "collapse"],
                   "Verify the delayed selection before writing once and moving the caret.")

        field.reset(value: "你好🎉世界", selection: oldSelection)
        time = 0
        var staleSelection = field.target()
        staleSelection.currentSelection = { oldSelection }
        let unconfirmedSelection = await replace(
            original: "🎉", replacement: "👍", range: start, target: staleSelection,
            deadline: 0.21, now: now, sleep: sleep
        )
        try expect(unconfirmedSelection.outcome, .failed(.selectionUnconfirmed),
                   "A selection update without matching readback should report the selection problem.")
        try expect(field.operations.contains("write") || field.operations.contains("restore"), false,
                   "An unverified selection must not write or restore without proof of ownership.")

        field.reset(value: "你好🎉世界", selection: oldSelection)
        var cancelled = false
        var pendingSelection = field.target()
        pendingSelection.currentSelection = { cancelled ? field.selection : oldSelection }
        _ = await replace(
            original: "🎉", replacement: "👍", range: start, target: pendingSelection, now: now,
            sleep: { _ in cancelled = true }, isCancelled: { cancelled }
        )
        try expect(field.selection, oldSelection, "Cancellation should restore an applied selection it still owns.")
        try expect(field.operations, ["read", "select", "read", "read", "restore"],
                   "Cancelling during selection confirmation must only restore the original selection.")

        field.reset(value: "你好🎉世界", selection: oldSelection)
        let movedCaret = NSRange(location: 0, length: 0)
        time = 0
        let movedSelection = await replace(
            original: "🎉", replacement: "👍", range: start, target: delayedSelection, now: now,
            sleep: { interval in
                time += interval
                field.selection = movedCaret
            }
        )
        try expect(movedSelection.outcome, .failed(.selectionUnconfirmed), "A later selection must stop the write.")
        try expect(field.selection, movedCaret, "A later selection belongs to the user.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowWrite = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: true)), "A failed text write should try to restore the selection.")
        try expect(field.value, "你好🎉世界", "A failed text write must keep the original text.")
        try expect(field.selection, NSRange(location: 6, length: 0), "The original selection should be restored.")
        try expect(field.operations, ["read", "select", "read", "write", "read", "restore"],
                   "A failed text write should restore the previous selection on the same target.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowWrite = false
        field.allowRestore = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: false)), "A failed restore should be reported, not treated as success.")
        try expect(field.value, "你好🎉世界", "A failed text write must still keep the original text.")
        try expect(field.selection, start, "If restore fails, the replacement selection may remain.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.writeIsNoOp = true
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.unverified), "An unchanged field must not be reported as replaced.")
        try expect(field.selection, oldSelection,
                   "When the original value and owned selection are unchanged, restore the pre-replacement selection.")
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
                   .failed(.textChanged), "An unconfirmed range should not start a replacement.")
        try expect(field.operations, ["read"], "An unsafe replace must not set a selection or write text.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.sameTarget = false
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.focusChanged), "A replacement must not start when the target is no longer focused.")
        try expect(field.value, "你好🎉世界", "A changed focus must not be written or restored onto.")
        try expect(field.operations.contains("select") || field.operations.contains("write") || field.operations.contains("restore"),
                   false, "A changed focus must not be written or restored onto.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.dropTargetAfterSelect = true
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.focusChanged), "A focus change after selection must not write or restore on the new target.")
        try expect(field.value, "你好🎉世界", "A focus change after selection must keep the original text.")
        try expect(field.operations, ["read", "select"], "Text must not be written or restored after the target changes.")

        field.reset(value: "你好🎉世界", selection: NSRange(location: 6, length: 0))
        field.allowWrite = false
        field.dropTargetOnWrite = true
        try expect((await replace(original: "🎉", replacement: "👍", range: start, target: field.target(), now: now, sleep: sleep)).outcome,
                   .failed(.textWriteFailed(restored: false)), "A focus change during a failed write must not restore onto the new target.")
        try expect(field.value, "你好🎉世界", "A failed write after a focus change must keep the original text.")
        try expect(field.operations, ["read", "select", "read", "write"], "A new focus must not receive a selection restore.")
    }

    @MainActor
    private static func checkAxNoOpPasteFallback() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(.verbatim(message)) }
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

        let repeated = NSRange(location: 0, length: 4)
        field.reset(value: "你好你好", selection: repeated)
        field.writeIsNoOp = true
        let shortened = await replace(
            original: "你好你好", replacement: "你好", range: repeated,
            target: field.target(usePaste: true), now: now, sleep: sleep
        )
        try expect(shortened.outcome, .replacedByPaste, "Unchanged repeated text must allow a single safe fallback.")
        try expect(field.value, "你好", "Fallback should remove exactly one copy.")
        try expect(field.operations.filter { $0 == "paste" }.count, 1, "Repeated text must only paste once.")

        field.reset(value: "你好🎉世界", selection: start)
        field.divergeAfterWrite = "你好👍世界"
        field.moveSelectionAfterWrite = NSRange(location: 0, length: 1)
        let moved = await replace(original: "🎉", replacement: "👍", range: start,
                                  target: field.target(), now: now, sleep: sleep)
        try expect(moved.outcome, .replacedCursorUncollapsed, "A moved selection should not invalidate confirmed text.")
        try expect(field.selection, NSRange(location: 0, length: 1), "Confirmation must preserve a new user selection.")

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
        try expect(cancelled.outcome, .submitted(.cancelled),
                   "Cancellation after an AX write must report submission without confirming it.")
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

        // End-to-end placeholder-reset confirmation followed by AX-no-op directed-paste replacement.
        time = 0
        let firstDictation = "测试测试测试。"
        let insertedConclusion = await InsertionConfirmation.confirm(
            inserted: firstDictation,
            valueBefore: "问问 Gemini\n",
            selection: NSRange(location: 9, length: 0),
            allowPlaceholderReset: true,
            deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time }, sleep: { time += $0 },
            sample: {
                InsertionConfirmation.Sample(
                    sameTarget: true, value: firstDictation,
                    selection: NSRange(location: 7, length: 0)
                )
            }
        )
        guard case .confirmed(let confirmedRange) = insertedConclusion else {
            throw AudioInputError("Placeholder-reset insertion did not produce a confirmed range.")
        }
        field.reset(value: firstDictation, selection: NSRange(location: 7, length: 0))
        field.writeIsNoOp = true
        time = 0
        let refined = await replace(
            original: firstDictation, replacement: "测试、测试、测试。", range: confirmedRange,
            target: field.target(usePaste: true), deadline: 0.21, interval: 0.07,
            now: { time }, sleep: { time += $0 }
        )
        try expect(refined.outcome, .replacedByPaste,
                   "Refining text confirmed via placeholder reset should succeed through directed paste.")
        try expect(field.value, "测试、测试、测试。",
                   "Refined text did not replace the placeholder-reset dictation.")
        try expect(field.selection, NSRange(location: 9, length: 0),
                   "Caret did not collapse to the end of the refined replacement.")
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
