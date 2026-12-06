import ApplicationServices
import Foundation

enum SupplementRecognition {
    enum Outcome: Equatable {
        case unchanged
        case replaced
        case submitted
        case degraded(ReplacementFailure)
        case discarded
    }

    struct Result {
        let text: String?
        let failures: [String]
    }

    /// Leading and trailing whitespace and newlines are removed the same way as
    /// insertion text. Comparison then uses Swift `String` equality, which
    /// follows Unicode canonical equivalence. Punctuation, case, and internal
    /// whitespace must match; there is no semantic or “mostly the same” matching.
    static func preparedTranscript(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isIdentical(_ supplement: String, toLocal local: String) -> Bool {
        let left = preparedTranscript(supplement)
        let right = preparedTranscript(local)
        return !left.isEmpty && left == right
    }

    static func loadRecognizer(_ source: Configuration.Source?) throws -> ([Float]) async throws -> String {
        guard let source, source != .local else {
            throw AudioInputError("请先在「双击增强」中选择重识别服务。")
        }
        do {
            guard let profile = try CloudProfile.load(source) else {
                throw AudioInputError("\(source.title)尚未配置。请在「语音识别」中保存配置。")
            }
            return try profile.recognizer(for: source)
        } catch let error as AudioInputError {
            throw error
        } catch {
            throw AudioInputError("\(source.title)的配置无效。请在「语音识别」中重新保存。")
        }
    }

    @MainActor
    static func enhance(
        _ original: String,
        rerecognize: (@MainActor () async throws -> String)?,
        correct: (@MainActor (String) async throws -> String)?
    ) async throws -> Result {
        var candidate: String?
        var failures: [String] = []
        if let rerecognize {
            try Task.checkCancellation()
            do {
                let text = preparedTranscript(try await rerecognize())
                guard !text.isEmpty else { throw AudioInputError("未返回文字。", noSpeech: true) }
                candidate = text
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let description = (error as? AudioInputError)?.noSpeech == true ? "未返回文字。" : error.localizedDescription
                failures.append("云端重识别：\(description)")
            }
        }
        if let correct {
            try Task.checkCancellation()
            do {
                let text = preparedTranscript(try await correct(candidate ?? original))
                guard !text.isEmpty else { throw AudioInputError("未返回纠错文字。") }
                candidate = text
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures.append("大模型纠错：\(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        return Result(text: candidate, failures: failures)
    }

    @MainActor
    static func apply(
        _ text: String, lease: RefineTakeStore.Lease, take: RefineTakeStore.Take,
        store: RefineTakeStore, replace: @MainActor (InsertionCredential, String) async -> ReplacementOutcome
    ) async -> Outcome {
        guard !Task.isCancelled, store.isValid(lease) else { return .discarded }
        let trimmed = preparedTranscript(text)
        guard !trimmed.isEmpty else { return .discarded }
        if isIdentical(trimmed, toLocal: take.transcript) { return .unchanged }
        guard case .confirmed(let credential) = take.insertion else {
            switch take.insertion {
            case .copiedToClipboard: return .degraded(.originalClipboardOnly)
            case .submitted(.unreadableTarget): return .degraded(.unreadableTarget)
            default: return .degraded(.originalUnconfirmed)
            }
        }
        let result = await replace(credential, trimmed)
        guard store.isValid(lease) else { return .discarded }
        switch result {
        case .replaced, .replacedCursorUncollapsed, .replacedByPaste, .replacedByPasteCursorUncollapsed:
            return .replaced
        case .submitted:
            return .submitted
        case .failed(let reason):
            return Task.isCancelled ? .discarded : .degraded(reason)
        }
    }

    @MainActor
    static func selfCheck() async throws {
        try await checkApply()
        try await checkFlow()
        try await checkEnhancement()
        try await checkRetryAndApplyCleanup()
        try checkMissingConfiguration()
    }

    @MainActor
    private static func checkEnhancement() async throws {
        let cases: [(Bool?, Bool?, String?, String?, Int)] = [
            (nil, nil, nil, nil, 0),
            (true, nil, nil, "云端", 0),
            (false, nil, nil, nil, 1),
            (nil, true, "原文", "纠错", 0),
            (nil, false, "原文", nil, 1),
            (true, true, "云端", "纠错", 0),
            (false, true, "原文", "纠错", 1),
            (true, false, "云端", "云端", 1),
            (false, false, "原文", nil, 2),
        ]
        for (asr, correction, input, candidate, failures) in cases {
            var received: [String] = []
            let recognize: (@MainActor () async throws -> String)?
            if let asr { recognize = { asr ? " 云端 " : " " } }
            else { recognize = nil }
            let correct: (@MainActor (String) async throws -> String)?
            if let correction {
                correct = { text in
                    received.append(text)
                    guard correction else { throw AudioInputError("模拟纠错超时。") }
                    return "纠错"
                }
            } else { correct = nil }
            let result = try await enhance("原文", rerecognize: recognize, correct: correct)
            guard received == (input.map { [$0] } ?? []), result.text == candidate, result.failures.count == failures else {
                throw AudioInputError("The enhancement pipeline selected the wrong transcript or reported the wrong failure.")
            }
        }
    }

    private static func checkMissingConfiguration() throws {
        do {
            _ = try loadRecognizer(nil)
            throw AudioInputError("A missing supplement should not load a recognizer.")
        } catch let error as AudioInputError {
            guard error.message.contains("选择重识别服务") else {
                throw AudioInputError("Missing supplement produced an unexpected error.")
            }
        }
        do {
            _ = try loadRecognizer(.local)
            throw AudioInputError("A local source should not be used as a supplement recognizer.")
        } catch let error as AudioInputError {
            guard error.message.contains("选择重识别服务") else {
                throw AudioInputError("A local supplement produced an unexpected error.")
            }
        }
    }

    @MainActor
    private static func checkApply() async throws {
        let store = RefineTakeStore()
        let start = 2_000.0
        // No live AX element is required to exercise write-back policy.
        store.record(samples: [0.2], transcript: "原文🎉", insertion: .copiedToClipboard, now: start)
        guard let lease = store.begin(now: start) else {
            throw AudioInputError("Could not start the supplement apply check.")
        }
        var replaced = false
        let degrade = await apply("补充结果", lease: lease.1, take: lease.0, store: store) { _, _ in
            replaced = true
            return .replaced
        }
        guard degrade == .degraded(.originalClipboardOnly), !replaced, store.isValid(lease.1) else {
            throw AudioInputError("A clipboard-only take should explain why it cannot be replaced.")
        }

        let focus = AXUIElementCreateApplication(1)
        let confirmed = InsertionCredential(pid: 1, focus: focus, field: focus, transcript: "原文🎉",
                                            utf16Range: NSRange(location: 0, length: 3))
        store.record(samples: [0.2], transcript: "原文🎉", insertion: .confirmed(confirmed), now: start)
        guard let replacedLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the confirmed-replace check.")
        }
        var didReplace = false
        let replacedOutcome = await apply("新🎉结果", lease: replacedLease.1, take: replacedLease.0, store: store) { credential, text in
            didReplace = credential.transcript == "原文🎉" && text == "新🎉结果"
            return didReplace ? .replaced : .failed(.notSafe)
        }
        guard replacedOutcome == .replaced, didReplace else {
            throw AudioInputError("A confirmed insertion should be replaced after a successful supplement result.")
        }

        store.record(samples: [0.2], transcript: "原文🎉", insertion: .copiedToClipboard, now: start)
        guard let discardedLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the discarded-result check.")
        }
        store.clear()
        var staleReplace = false
        let discarded = await apply("迟到结果", lease: discardedLease.1, take: discardedLease.0, store: store) { _, _ in
            staleReplace = true
            return .replaced
        }
        guard discarded == .discarded, !staleReplace else {
            throw AudioInputError("A result after the take was cleared must be discarded.")
        }

        store.record(samples: [0.2], transcript: "原文🎉", insertion: .copiedToClipboard, now: start)
        guard let emptyLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the empty-result check.")
        }
        let empty = await apply("   ", lease: emptyLease.1, take: emptyLease.0, store: store) { _, _ in .replaced }
        guard empty == .discarded else {
            throw AudioInputError("An empty supplement transcript must not replace or copy over the original.")
        }

        try checkComparison()
        try await checkIdenticalShortCircuit()
        try await checkDifferentOutcomes()
    }

    private static func checkComparison() throws {
        func expect(_ actual: Bool, _ expected: Bool, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(message) }
        }
        try expect(isIdentical("你好。", toLocal: "你好。"), true, "Identical prepared transcripts should match.")
        try expect(isIdentical("  你好。\n", toLocal: "你好。  "), true,
                   "Leading and trailing whitespace should be trimmed before comparison, as for insertion.")
        try expect(isIdentical("你好。", toLocal: "你好"), false,
                   "A punctuation difference must not be treated as identical.")
        try expect(isIdentical("Hello", toLocal: "hello"), false,
                   "A case difference must not be treated as identical.")
        try expect(isIdentical("你好 世界", toLocal: "你好世界"), false,
                   "An internal whitespace difference must not be treated as identical.")
        try expect(isIdentical("   ", toLocal: "   "), false,
                   "An empty prepared transcript must not be treated as an identical result.")
        try expect(isIdentical("", toLocal: "你好"), false,
                   "An empty supplement must not be treated as identical to a local result.")
    }

    @MainActor
    private static func checkIdenticalShortCircuit() async throws {
        let store = RefineTakeStore()
        let start = 2_100.0
        let focus = AXUIElementCreateApplication(1)
        let confirmed = InsertionCredential(pid: 1, focus: focus, field: focus, transcript: "原文🎉",
                                            utf16Range: NSRange(location: 0, length: 3))
        store.record(samples: [0.3], transcript: "  原文🎉\n", insertion: .confirmed(confirmed), now: start)
        guard let lease = store.begin(now: start) else {
            throw AudioInputError("Could not start the identical-result check.")
        }
        var replacements = 0
        let same = await apply("原文🎉  ", lease: lease.1, take: lease.0, store: store) { _, _ in
            replacements += 1
            return .replaced
        }
        guard same == .unchanged, replacements == 0 else {
            throw AudioInputError("An identical supplement result must not start a replacement.")
        }

        store.record(samples: [0.3], transcript: "原文🎉", insertion: .copiedToClipboard, now: start)
        guard let noCredential = store.begin(now: start) else {
            throw AudioInputError("Could not start the identical result check without a credential.")
        }
        let sameWithoutCredential = await apply("原文🎉", lease: noCredential.1, take: noCredential.0, store: store) { _, _ in
            replacements += 1
            return .replaced
        }
        guard sameWithoutCredential == .unchanged, replacements == 0 else {
            throw AudioInputError("An identical result without a credential must still skip replacement.")
        }

        store.record(samples: [0.3], transcript: "原文🎉", insertion: .confirmed(confirmed), now: start)
        guard let stale = store.begin(now: start) else {
            throw AudioInputError("Could not start the stale identical-result check.")
        }
        store.clear()
        let lateSame = await apply("原文🎉", lease: stale.1, take: stale.0, store: store) { _, _ in
            replacements += 1
            return .replaced
        }
        guard lateSame == .discarded, replacements == 0 else {
            throw AudioInputError("A late identical result must be discarded without a same-result notice path.")
        }
    }

    @MainActor
    private static func checkDifferentOutcomes() async throws {
        let store = RefineTakeStore()
        let start = 2_200.0
        let focus = AXUIElementCreateApplication(1)
        let confirmed = InsertionCredential(pid: 1, focus: focus, field: focus, transcript: "你好。",
                                            utf16Range: NSRange(location: 0, length: 3))
        store.record(samples: [0.3], transcript: "你好。", insertion: .confirmed(confirmed), now: start)
        guard let replacedLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the different-result replace check.")
        }
        var replacements = 0
        let replaced = await apply("你好", lease: replacedLease.1, take: replacedLease.0, store: store) { _, text in
            replacements += 1
            return text == "你好" ? .replaced : .failed(.notSafe)
        }
        guard replaced == .replaced, replacements == 1 else {
            throw AudioInputError("A punctuation difference should be replaced when the write is confirmed.")
        }

        store.record(samples: [0.3], transcript: "你好。", insertion: .confirmed(confirmed), now: start)
        guard let failedLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the different-result degrade check.")
        }
        let blocked = await apply("你好", lease: failedLease.1, take: failedLease.0, store: store) { _, _ in
            replacements += 1
            return .failed(.selectionUnconfirmed)
        }
        guard blocked == .degraded(.selectionUnconfirmed), replacements == 2 else {
            throw AudioInputError("A blocked replacement must retain the reason from the inserter.")
        }

        store.record(samples: [0.3], transcript: "你好。", insertion: .confirmed(confirmed), now: start)
        guard let submittedLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the submitted-replace check.")
        }
        let submitted = await apply("你好", lease: submittedLease.1, take: submittedLease.0, store: store) { _, _ in
            replacements += 1
            return .submitted(.confirmationTimeout)
        }
        guard submitted == .submitted, replacements == 3 else {
            throw AudioInputError("A write that was issued but not confirmed must be submitted, not marked replaced or unchanged.")
        }

        store.record(samples: [0.3], transcript: "你好。", insertion: .submitted(.confirmationTimeout), now: start)
        guard let copyLease = store.begin(now: start) else {
            throw AudioInputError("Could not start the unconfirmed different-result check.")
        }
        let degraded = await apply("你好", lease: copyLease.1, take: copyLease.0, store: store) { _, _ in
            replacements += 1
            return .replaced
        }
        guard degraded == .degraded(.originalUnconfirmed), replacements == 3 else {
            throw AudioInputError("An unconfirmed original write must explain why replacement was skipped.")
        }
    }

    @MainActor
    private static func checkFlow() async throws {
        actor Probe {
            var started = 0
            var cancelled = false
            func recognize(_ samples: [Float]) async throws -> String {
                started += 1
                try await Task.sleep(for: .milliseconds(80))
                try Task.checkCancellation()
                return "线上🎉结果"
            }
            func fail(_ samples: [Float]) async throws -> String {
                started += 1
                throw AudioInputError("网络连接中断。请检查网络后重试。")
            }
            func hang(_ samples: [Float]) async throws -> String {
                started += 1
                try await Task.sleep(for: .milliseconds(500))
                try Task.checkCancellation()
                cancelled = Task.isCancelled
                return "不应写回"
            }
        }

        let store = RefineTakeStore()
        let start = 3_000.0
        let probe = Probe()
        store.record(samples: [0.4, 0.5], transcript: "本地原文", insertion: .copiedToClipboard, now: start)
        guard let lease = store.begin(now: start), let samples = lease.0.samples else {
            throw AudioInputError("Could not start the supplement recognition flow.")
        }
        let text = try await probe.recognize(samples)
        let outcome = await apply(text, lease: lease.1, take: lease.0, store: store) { _, _ in .replaced }
        guard outcome == .degraded(.originalClipboardOnly), await probe.started == 1 else {
            throw AudioInputError("A successful supplement result should be offered when replacement is unconfirmed.")
        }

        store.record(samples: [0.6], transcript: "失败原文", insertion: .copiedToClipboard, now: start)
        guard let failed = store.begin(now: start), let failedSamples = failed.0.samples else {
            throw AudioInputError("Could not start the network-failure flow.")
        }
        do {
            _ = try await probe.fail(failedSamples)
            throw AudioInputError("The failing recognizer should have thrown.")
        } catch let error as AudioInputError {
            guard error.message.contains("网络") else { throw error }
        }
        store.release(failed.1)
        guard store.current(now: start)?.transcript == "失败原文" else {
            throw AudioInputError("A network failure must keep the original retained take.")
        }

        store.record(samples: [0.7], transcript: "取消原文", insertion: .copiedToClipboard, now: start)
        guard let hanging = store.begin(now: start), let hangingSamples = hanging.0.samples else {
            throw AudioInputError("Could not start the cancellation flow.")
        }
        let task = Task { try await probe.hang(hangingSamples) }
        task.cancel()
        do {
            _ = try await task.value
            throw AudioInputError("A cancelled supplement request should not return a transcript.")
        } catch is CancellationError {
        } catch let error as AudioInputError where error.message.contains("取消") {
        } catch {
            if !task.isCancelled { throw error }
        }
        store.release(hanging.1)
        var lateReplace = false
        let late = await apply("不应写回", lease: hanging.1, take: hanging.0, store: store) { _, _ in
            lateReplace = true
            return .replaced
        }
        guard late == .discarded, !lateReplace else {
            throw AudioInputError("A cancelled or released supplement result must not be written back.")
        }
    }

    @MainActor
    private static func checkRetryAndApplyCleanup() async throws {
        let (requests, requested) = AsyncStream<CheckedContinuation<String, Never>>.makeStream()
        let (writes, written) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        let controller = DictationController(recognize: { _ in "" }, insert: { _ in .copiedToClipboard })
        var applied: [String] = []
        var obsoleteCorrection = false
        let first = controller.refine(run: {
            try await enhance("原文", rerecognize: {
                await withCheckedContinuation { requested.yield($0) }
            }, correct: { _ in
                obsoleteCorrection = true
                return "stale correction"
            })
        }, apply: { result in
            if let text = result.text { applied.append(text) }
        })
        var request = requests.makeAsyncIterator()
        guard let first, let late = await request.next() else {
            throw AudioInputError("Could not pause the first refine request.")
        }
        controller.cancel()
        let retry = controller.refine(run: { Result(text: "retry", failures: []) }) { result in
            if let text = result.text { applied.append(text) }
            await withCheckedContinuation { written.yield($0) }
        }
        late.resume(returning: "stale")
        await first.value
        var write = writes.makeAsyncIterator()
        guard let retry, let finish = await write.next() else {
            throw AudioInputError("Could not pause the retried replacement.")
        }
        controller.cancel()
        let stayedBusy = controller.isWriting && controller.state == .refining
        finish.resume()
        await retry.value
        guard !obsoleteCorrection, applied == ["retry"], stayedBusy, controller.state == .idle, !controller.isWriting else {
            throw AudioInputError("A late result must not apply, and cancellation must wait for replacement cleanup.")
        }
    }
}
