import Foundation

/// Classifies a posted Command-V insertion. Paste itself has no delivery
/// acknowledgment; this only interprets later accessibility evidence.
enum InsertionConfirmation {
    static let deadline: TimeInterval = 0.8
    static let interval: TimeInterval = 0.07
    static let clipboardHold: TimeInterval = 0.2

    struct Sample: Equatable {
        var sameTarget: Bool
        var value: String?
        var selection: NSRange? = nil
        var cancelled: Bool = false
    }

    enum Observation: Equatable {
        case confirmed(NSRange)
        case unreadable
        case unchanged
        case diverged
        case focusChanged
        case cancelled
    }

    enum Conclusion: Equatable {
        case confirmed(NSRange)
        case submitted(InsertionSubmitReason)
        case unverified(InsertionUnverifiedReason)
        case cancelled
    }

    struct Baseline {
        let valueBefore: String
        let selection: NSRange
        let expectedRange: NSRange
        let prefixRange: NSRange
        let expectedPrefix: String
        let expectedValueIfAmbiguous: String?
        let doubledInserted: String?
        let doubledRange: NSRange?

        init?(inserted: String, valueBefore: String?, selection: NSRange?, allowPlaceholderReset: Bool) {
            guard let valueBefore, let selection,
                  InsertionSafety.isValidRange(selection, utf16Count: InsertionSafety.utf16Length(valueBefore)) else {
                return nil
            }
            self.valueBefore = valueBefore
            self.selection = selection
            let insertedLength = InsertionSafety.utf16Length(inserted)
            self.expectedRange = NSRange(location: selection.location, length: insertedLength)
            self.prefixRange = NSRange(location: 0, length: selection.location)
            self.expectedPrefix = InsertionSafety.text(in: valueBefore, range: prefixRange) ?? ""
            let doubled = (allowPlaceholderReset && !inserted.isEmpty) ? inserted + inserted : nil
            self.doubledInserted = doubled
            self.doubledRange = doubled.map { NSRange(location: 0, length: InsertionSafety.utf16Length($0)) }
            // Existing matching text at either edge makes a range-only readback ambiguous.
            let suffix = NSRange(location: NSMaxRange(selection), length: insertedLength)
            if InsertionSafety.canReplace(original: inserted, in: valueBefore, range: expectedRange)
                || (selection.length > 0 && InsertionSafety.canReplace(original: inserted, in: valueBefore, range: suffix)) {
                expectedValueIfAmbiguous = InsertionSafety.applyingInsertion(
                    to: valueBefore, selection: selection, inserted: inserted
                )?.value
            } else {
                expectedValueIfAmbiguous = nil
            }
        }
    }

    static func observe(
        inserted: String, valueBefore: String?, selection: NSRange?, sample: Sample,
        allowPlaceholderReset: Bool = false
    ) -> Observation {
        observe(
            inserted: inserted,
            baseline: Baseline(inserted: inserted, valueBefore: valueBefore, selection: selection,
                               allowPlaceholderReset: allowPlaceholderReset),
            sample: sample,
            allowPlaceholderReset: allowPlaceholderReset
        )
    }

    static func observe(
        inserted: String, baseline: Baseline?, sample: Sample,
        allowPlaceholderReset: Bool = false
    ) -> Observation {
        if sample.cancelled { return .cancelled }
        if !sample.sameTarget { return .focusChanged }
        guard let baseline else { return .unreadable }
        guard let value = sample.value else { return .unreadable }
        if value == baseline.valueBefore { return .unchanged }
        if let doubled = baseline.doubledInserted, let range = baseline.doubledRange,
           InsertionSafety.canReplace(original: doubled, in: value, range: range) {
            return .diverged
        }
        if let expected = baseline.expectedValueIfAmbiguous, value != expected { return .diverged }
        let prefixMatches = InsertionSafety.text(in: value, range: baseline.prefixRange) == baseline.expectedPrefix
        if prefixMatches, InsertionSafety.canReplace(original: inserted, in: value, range: baseline.expectedRange) {
            let next = NSRange(location: NSMaxRange(baseline.expectedRange), length: baseline.expectedRange.length)
            if baseline.expectedValueIfAmbiguous == nil, InsertionSafety.canReplace(original: inserted, in: value, range: next) {
                return .diverged
            }
            return .confirmed(baseline.expectedRange)
        }
        // Rich-text editors (such as Quill's CSS ::before placeholder) can expose
        // placeholder text in AXValue with a collapsed caret after it, then drop the
        // placeholder on first paste so the field holds only `inserted` from 0.
        if allowPlaceholderReset, !inserted.isEmpty, baseline.selection.length == 0, baseline.selection.location > 0,
           value == inserted {
            let insertedLength = baseline.expectedRange.length
            if sample.selection == NSRange(location: insertedLength, length: 0) {
                return .confirmed(NSRange(location: 0, length: insertedLength))
            }
        }
        return .diverged
    }

    static func conclude(observations: [Observation], hadBaseline: Bool) -> Conclusion {
        if observations.contains(.cancelled) { return .cancelled }
        if observations.contains(.focusChanged) { return .unverified(.focusChanged) }
        if case .confirmed(let range) = observations.last { return .confirmed(range) }
        if observations.contains(.diverged) { return .unverified(.valueDiverged) }
        if hadBaseline, observations.contains(.unchanged) {
            if observations.last == .unreadable {
                return .submitted(.confirmationTimeout)
            }
            return .unverified(.valueUnchanged)
        }
        if hadBaseline { return .submitted(.confirmationTimeout) }
        return .submitted(.unreadableTarget)
    }

    @MainActor
    static func confirm(
        inserted: String,
        valueBefore: String?,
        selection: NSRange?,
        allowPlaceholderReset: Bool = false,
        deadline: TimeInterval = deadline,
        interval: TimeInterval = interval,
        clipboardHold: TimeInterval = clipboardHold,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) async -> Void = { interval in
            await withCheckedContinuation { continuation in
                DispatchQueue.main.asyncAfter(deadline: .now() + interval) { continuation.resume() }
            }
        },
        sample: @escaping () -> Sample,
        afterClipboardHold: (() -> Void)? = nil
    ) async -> Conclusion {
        let start = now()
        var held = false
        var observations: [Observation] = []
        let baseline = Baseline(
            inserted: inserted, valueBefore: valueBefore, selection: selection,
            allowPlaceholderReset: allowPlaceholderReset
        )
        let hadBaseline = baseline != nil

        func releaseClipboard() async {
            guard !held else { return }
            held = true
            guard let afterClipboardHold else { return }
            let remaining = clipboardHold - (now() - start)
            if remaining > 0 { await sleep(remaining) }
            afterClipboardHold()
        }

        while true {
            if Task.isCancelled {
                await releaseClipboard()
                return .cancelled
            }
            let observation = observe(
                inserted: inserted, baseline: baseline,
                sample: sample(), allowPlaceholderReset: allowPlaceholderReset
            )
            observations.append(observation)
            switch observation {
            case .confirmed(let range):
                if afterClipboardHold == nil || now() - start >= clipboardHold {
                    await releaseClipboard()
                    return .confirmed(range)
                }
            case .cancelled:
                await releaseClipboard()
                return .cancelled
            case .focusChanged:
                await releaseClipboard()
                return .unverified(.focusChanged)
            case .diverged, .unchanged, .unreadable:
                break
            }
            let elapsed = now() - start
            if elapsed >= clipboardHold { await releaseClipboard() }
            if elapsed >= deadline {
                await releaseClipboard()
                return conclude(observations: observations, hadBaseline: hadBaseline)
            }
            await sleep(min(interval, deadline - elapsed))
        }
    }

    @MainActor
    static func selfCheck() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(.verbatim(message)) }
        }

        let before = "你好世界"
        let selection = NSRange(location: 2, length: 0)
        let inserted = "🎉"
        let after = "你好🎉世界"
        // Confirmation depends on the UTF-16 insertion range, not a full-string match.
        let withSuffix = "你好🎉世界！"
        try expect(
            observe(inserted: inserted, valueBefore: before, selection: selection,
                    sample: Sample(sameTarget: true, value: withSuffix)),
            .confirmed(NSRange(location: 2, length: 2)),
            "A later suffix outside the inserted range should still confirm the insertion."
        )
        try expect(
            observe(inserted: inserted, valueBefore: before, selection: selection,
                    sample: Sample(sameTarget: true, value: "你好🎉🎉世界")),
            .diverged, "Two copies must not authorize replacing only the first copy."
        )
        try expect(
            observe(inserted: inserted, valueBefore: before, selection: selection,
                    sample: Sample(sameTarget: true, value: "你好🎉🎉世界！")),
            .diverged, "Two copies followed by a trailing suffix change must still be rejected as diverged."
        )
        // Unchanged text that already starts with the inserted string at the caret must stay unchanged,
        // while an actual single insertion before that same prefix still confirms.
        try expect(
            observe(inserted: "你好", valueBefore: before, selection: NSRange(location: 0, length: 0),
                    sample: Sample(sameTarget: true, value: before)),
            .unchanged, "Existing text matching the inserted string at the caret must not confirm an unapplied paste."
        )
        for length in [0, 2] {
            try expect(
                observe(inserted: "你好", valueBefore: before, selection: NSRange(location: 0, length: length),
                        sample: Sample(sameTarget: true, value: before + "！")),
                .diverged, "An edit elsewhere must not authorize replacing an existing matching phrase."
            )
        }
        try expect(
            observe(inserted: "你好", valueBefore: before, selection: NSRange(location: 0, length: 0),
                    sample: Sample(sameTarget: true, value: "你好" + before)),
            .confirmed(NSRange(location: 0, length: 2)),
            "A single insertion immediately before identical existing text should still confirm."
        )
        try expect(
            observe(inserted: "你好", valueBefore: "世界", selection: NSRange(location: 0, length: 0),
                    sample: Sample(sameTarget: true, value: "你好世界！")),
            .confirmed(NSRange(location: 0, length: 2)),
            "A single insertion with a later trailing suffix change should still confirm."
        )
        try expect(
            observe(inserted: "你好", valueBefore: "世界", selection: NSRange(location: 0, length: 0),
                    sample: Sample(sameTarget: true, value: "你好你好世界！")),
            .diverged, "A duplicated insertion with a later trailing suffix change must be rejected as diverged."
        )
        try expect(
            observe(inserted: "你好", valueBefore: "请输入", selection: NSRange(location: 3, length: 0),
                    sample: Sample(sameTarget: true, value: "你好你好！"), allowPlaceholderReset: true),
            .diverged, "A duplicated placeholder-reset insertion with a trailing suffix change must be rejected."
        )

        // Delayed accessibility readback becomes confirmable.
        var tick = 0
        var time = 0.0
        var samplesUsed = 0
        let delayed = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: {
                samplesUsed += 1
                defer { tick += 1 }
                if tick < 2 { return Sample(sameTarget: true, value: before) }
                return Sample(sameTarget: true, value: after)
            }
        )
        try expect(delayed, .confirmed(NSRange(location: 2, length: 2)),
                   "A delayed but matching accessibility value should confirm the insertion.")
        try expect(time < 0.8, true, "Confirmation should return before the deadline once evidence appears.")
        try expect(samplesUsed >= 3, true, "The confirmer should poll rather than wait a single fixed delay.")

        time = 0
        let intermediate = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.28, interval: 0.07, now: { time }, sleep: { time += $0 },
            sample: { Sample(sameTarget: true, value: time == 0 ? "你好" : after) }
        )
        try expect(intermediate, .confirmed(NSRange(location: 2, length: 2)),
                   "An intermediate accessibility value should allow the editor to finish its update.")

        // Unreadable target with no baseline: submitted, not a warning and not success.
        time = 0
        let unreadable = await confirm(
            inserted: inserted, valueBefore: nil, selection: nil,
            deadline: 0.28, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: { Sample(sameTarget: true, value: nil) }
        )
        try expect(unreadable, .submitted(.unreadableTarget),
                   "A posted paste into a still-focused field with no readable value must not be called confirmed or a failed write.")

        // Baseline unchanged until timeout: likely did not land.
        time = 0
        let unchanged = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.28, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: { Sample(sameTarget: true, value: before) }
        )
        try expect(unchanged, .unverified(.valueUnchanged),
                   "A readable field that never changes should stay unverified, not marked submitted or confirmed.")

        // Focus change after the paste is posted.
        time = 0
        tick = 0
        let lostFocus = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: {
                defer { tick += 1 }
                if tick == 0 { return Sample(sameTarget: true, value: before) }
                return Sample(sameTarget: false, value: after)
            }
        )
        try expect(lostFocus, .unverified(.focusChanged),
                   "A focus change after posting paste must not be reported as a confirmed write.")
        try expect(time < 0.8, true, "A focus change should stop waiting instead of polling until timeout.")

        // User or IME changed the field to something other than the insertion.
        time = 0
        tick = 0
        let edited = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: {
                defer { tick += 1 }
                if tick == 0 { return Sample(sameTarget: true, value: before) }
                return Sample(sameTarget: true, value: "你好别的")
            }
        )
        try expect(edited, .unverified(.valueDiverged),
                   "A later user or IME edit must not be classified as a confirmed insertion.")

        // Cancellation must not report success even if a later sample would match.
        time = 0
        tick = 0
        var seenAfterCancel = false
        let cancelled = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: {
                defer { tick += 1 }
                if tick == 0 { return Sample(sameTarget: true, value: before) }
                if tick == 1 { return Sample(sameTarget: true, value: before, cancelled: true) }
                seenAfterCancel = true
                return Sample(sameTarget: true, value: after)
            }
        )
        try expect(cancelled, .cancelled, "A cancelled confirmation must not be reported as success.")
        try expect(seenAfterCancel, false, "Polling must stop after cancellation and must not keep reading later values.")

        try expect(
            conclude(observations: [.confirmed(selection), .diverged], hadBaseline: true),
            .unverified(.valueDiverged),
            "An early matching readback must not hide a later duplicate or user edit."
        )
        try expect(
            conclude(observations: [.unchanged, .unreadable, .unchanged], hadBaseline: true),
            .unverified(.valueUnchanged),
            "Timeout with an unchanged baseline should be unverified."
        )
        try expect(
            conclude(observations: [.unchanged, .unreadable, .unreadable], hadBaseline: true),
            .submitted(.confirmationTimeout),
            "If the field later becomes unreadable, do not treat earlier unchanged samples as a failed write."
        )

        time = 0
        tick = 0
        let laterUnreadable = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.28, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: {
                defer { tick += 1 }
                if tick == 0 { return Sample(sameTarget: true, value: before) }
                return Sample(sameTarget: true, value: nil)
            }
        )
        try expect(laterUnreadable, .submitted(.confirmationTimeout),
                   "A readable baseline that becomes unreadable should be submitted, not a failure warning.")

        var released = 0
        time = 0
        tick = 0
        let confirmedHold = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time },
            sleep: { time += $0 },
            sample: {
                defer { tick += 1 }
                if tick < 1 { return Sample(sameTarget: true, value: before) }
                return Sample(sameTarget: true, value: after)
            },
            afterClipboardHold: { released += 1 }
        )
        try expect(confirmedHold, .confirmed(NSRange(location: 2, length: 2)),
                   "Clipboard release must not change a confirmed outcome.")
        try expect(released, 1, "The clipboard should be released exactly once.")
        try expect(time >= 0.2, true, "Early readback must not release the clipboard before its minimum hold.")

        released = 0
        time = 0
        let duplicateAfterMatch = await confirm(
            inserted: inserted, valueBefore: before, selection: selection,
            deadline: 0.28, interval: 0.07, clipboardHold: 0.2,
            now: { time }, sleep: { time += $0 },
            sample: { Sample(sameTarget: true, value: time < 0.07 ? after : "你好🎉🎉世界") },
            afterClipboardHold: { released += 1 }
        )
        try expect(duplicateAfterMatch, .unverified(.valueDiverged),
                   "A duplicate arriving during clipboard hold must invalidate the early match.")
        try expect(released, 1, "A rejected duplicate should release the clipboard once.")

        // Empty rich-text placeholder (e.g. Quill ::before) drops on first paste so text lands at 0.
        let placeholder = "问问 Gemini\n"
        let placeholderCaret = NSRange(location: 9, length: 0)
        let dictation = "测试测试测试。"
        let dictationRange = NSRange(location: 0, length: 7)
        let dictationEnd = NSRange(location: 7, length: 0)
        try expect(
            observe(
                inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
                sample: Sample(sameTarget: true, value: dictation, selection: dictationEnd),
                allowPlaceholderReset: true
            ),
            .confirmed(dictationRange),
            "First paste replacing a leading AX placeholder should confirm at range 0 when value and end caret match."
        )
        try expect(
            observe(
                inserted: "你好🎉", valueBefore: placeholder, selection: placeholderCaret,
                sample: Sample(sameTarget: true, value: "你好🎉", selection: NSRange(location: 4, length: 0)),
                allowPlaceholderReset: true
            ),
            .confirmed(NSRange(location: 0, length: 4)),
            "Placeholder-reset confirmation must use UTF-16 range lengths for emoji."
        )
        // Safety boundaries for placeholder-reset confirmation.
        try expect(
            observe(
                inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
                sample: Sample(sameTarget: true, value: dictation, selection: dictationEnd),
                allowPlaceholderReset: false
            ),
            .diverged,
            "Replacement path must not allow whole-field placeholder reset."
        )
        try expect(
            observe(
                inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
                sample: Sample(sameTarget: true, value: dictation, selection: nil),
                allowPlaceholderReset: true
            ),
            .diverged,
            "Placeholder-reset confirmation must require a readable matching end caret."
        )
        try expect(
            observe(
                inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
                sample: Sample(sameTarget: true, value: dictation, selection: NSRange(location: 6, length: 0)),
                allowPlaceholderReset: true
            ),
            .diverged,
            "Placeholder-reset confirmation must reject a mismatched post-paste caret."
        )
        try expect(
            observe(
                inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
                sample: Sample(sameTarget: true, value: dictation + dictation, selection: NSRange(location: 14, length: 0)),
                allowPlaceholderReset: true
            ),
            .diverged,
            "Duplicated paste into a placeholder field must stay diverged."
        )
        // Equal-length placeholder + duplicate paste (e.g. 5-char placeholder replaced by 5+5 duplicate)
        // must not match the second copy at expected.range.
        for allowReset in [false, true] {
            try expect(
                observe(
                    inserted: "你好世界呀", valueBefore: "请开始说话", selection: NSRange(location: 5, length: 0),
                    sample: Sample(sameTarget: true, value: "你好世界呀你好世界呀", selection: NSRange(location: 10, length: 0)),
                    allowPlaceholderReset: allowReset
                ),
                .diverged,
                "Equal-length placeholder disappearing with a duplicate paste must stay diverged."
            )
        }
        try expect(
            observe(
                inserted: "你好世界呀", valueBefore: "你好世界呀", selection: NSRange(location: 5, length: 0),
                sample: Sample(sameTarget: true, value: "你好世界呀你好世界呀", selection: NSRange(location: 10, length: 0)),
                allowPlaceholderReset: true
            ),
            .diverged,
            "A placeholder whose text equals the transcript must still reject a duplicate paste."
        )
        try expect(
            observe(
                inserted: "你好世界呀", valueBefore: "你好世界呀", selection: NSRange(location: 5, length: 0),
                sample: Sample(sameTarget: true, value: "你好世界呀你好世界呀", selection: NSRange(location: 10, length: 0)),
                allowPlaceholderReset: false
            ),
            .confirmed(NSRange(location: 5, length: 5)),
            "Intentionally pasting the same phrase after a real draft should still confirm."
        )
        // Normal draft overwritten to only the pasted text (no pre-write placeholder evidence) must stay diverged.
        try expect(
            observe(
                inserted: "新听写", valueBefore: "保留这段草稿", selection: NSRange(location: 2, length: 0),
                sample: Sample(sameTarget: true, value: "新听写", selection: NSRange(location: 3, length: 0)),
                allowPlaceholderReset: false
            ),
            .diverged,
            "A normal draft wiped to only the pasted text must not be confirmed."
        )
        try expect(
            observe(
                inserted: dictation, valueBefore: dictation, selection: dictationEnd,
                sample: Sample(sameTarget: true, value: dictation, selection: dictationEnd),
                allowPlaceholderReset: true
            ),
            .unchanged,
            "An unchanged field that already matched the transcript must not confirm via placeholder reset."
        )
        try expect(
            observe(
                inserted: dictation, valueBefore: placeholder, selection: NSRange(location: 2, length: 2),
                sample: Sample(sameTarget: true, value: dictation, selection: dictationEnd),
                allowPlaceholderReset: true
            ),
            .diverged,
            "Non-collapsed selection must not confirm via placeholder reset."
        )

        released = 0
        time = 0
        let placeholderConfirmed = await confirm(
            inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
            allowPlaceholderReset: true, deadline: 0.8, interval: 0.07, clipboardHold: 0.2,
            now: { time }, sleep: { time += $0 },
            sample: {
                time < 0.07
                    ? Sample(sameTarget: true, value: placeholder, selection: placeholderCaret)
                    : Sample(sameTarget: true, value: dictation, selection: dictationEnd)
            },
            afterClipboardHold: { released += 1 }
        )
        try expect(placeholderConfirmed, .confirmed(dictationRange),
                   "Delayed readback after placeholder reset should confirm at range 0.")
        try expect(released, 1, "Placeholder-reset confirmation should release the clipboard once.")

        released = 0
        time = 0
        let placeholderDuplicate = await confirm(
            inserted: dictation, valueBefore: placeholder, selection: placeholderCaret,
            allowPlaceholderReset: true, deadline: 0.28, interval: 0.07, clipboardHold: 0.2,
            now: { time }, sleep: { time += $0 },
            sample: {
                time < 0.07
                    ? Sample(sameTarget: true, value: dictation, selection: dictationEnd)
                    : Sample(sameTarget: true, value: dictation + dictation, selection: NSRange(location: 14, length: 0))
            },
            afterClipboardHold: { released += 1 }
        )
        try expect(placeholderDuplicate, .unverified(.valueDiverged),
                   "A duplicate arriving during clipboard hold must invalidate an early placeholder-reset match.")
        try expect(released, 1, "A rejected placeholder-reset duplicate should release the clipboard once.")
    }
}
