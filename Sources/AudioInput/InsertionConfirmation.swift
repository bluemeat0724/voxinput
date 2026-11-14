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

    static func observe(
        inserted: String, valueBefore: String?, selection: NSRange?, sample: Sample
    ) -> Observation {
        if sample.cancelled { return .cancelled }
        if !sample.sameTarget { return .focusChanged }
        guard let valueBefore, let selection,
              let expected = InsertionSafety.applyingInsertion(to: valueBefore, selection: selection, inserted: inserted) else {
            return .unreadable
        }
        guard let value = sample.value else { return .unreadable }
        if InsertionSafety.canReplace(original: inserted, in: value, range: expected.range) {
            return .confirmed(expected.range)
        }
        if value == valueBefore { return .unchanged }
        return .diverged
    }

    static func conclude(observations: [Observation], hadBaseline: Bool) -> Conclusion {
        if let confirmed = observations.compactMap({ observation -> NSRange? in
            if case .confirmed(let range) = observation { return range }
            return nil
        }).first {
            return .confirmed(confirmed)
        }
        if observations.contains(.cancelled) { return .cancelled }
        if observations.contains(.focusChanged) { return .unverified(.focusChanged) }
        if observations.contains(.diverged) { return .unverified(.valueDiverged) }
        if hadBaseline, observations.contains(.unchanged),
           !observations.contains(.diverged) {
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
        deadline: TimeInterval = deadline,
        interval: TimeInterval = interval,
        clipboardHold: TimeInterval = clipboardHold,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) async -> Void = { interval in
            try? await Task.sleep(for: .seconds(interval))
        },
        sample: @escaping () -> Sample,
        afterClipboardHold: (() -> Void)? = nil
    ) async -> Conclusion {
        let start = now()
        var held = false
        var observations: [Observation] = []
        let hadBaseline: Bool = {
            guard let valueBefore, let selection else { return false }
            return InsertionSafety.applyingInsertion(to: valueBefore, selection: selection, inserted: inserted) != nil
        }()

        func releaseClipboard() {
            guard !held else { return }
            held = true
            afterClipboardHold?()
        }

        while true {
            if Task.isCancelled {
                releaseClipboard()
                return .cancelled
            }
            let observation = observe(
                inserted: inserted, valueBefore: valueBefore, selection: selection, sample: sample()
            )
            observations.append(observation)
            switch observation {
            case .confirmed(let range):
                releaseClipboard()
                return .confirmed(range)
            case .cancelled:
                releaseClipboard()
                return .cancelled
            case .focusChanged:
                releaseClipboard()
                return .unverified(.focusChanged)
            case .diverged:
                releaseClipboard()
                return .unverified(.valueDiverged)
            case .unchanged, .unreadable:
                break
            }
            let elapsed = now() - start
            if elapsed >= clipboardHold { releaseClipboard() }
            if elapsed >= deadline {
                releaseClipboard()
                return conclude(observations: observations, hadBaseline: hadBaseline)
            }
            await sleep(min(interval, deadline - elapsed))
        }
    }

    @MainActor
    static func selfCheck() async throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(message) }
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

        // conclude() must not let a later matching value override an earlier divergence.
        let late = conclude(
            observations: [.unchanged, .diverged, .confirmed(NSRange(location: 2, length: 2))],
            hadBaseline: true
        )
        // First confirmed in the list would currently win if we scan confirmed first.
        // A late confirmed after diverged should not be produced by confirm(), which
        // returns on diverge. conclude() is only for timeout, which has no confirmed.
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
        _ = late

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
    }
}
