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
        let failures: [InterfaceText]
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
                throw AudioInputError("\(source.titleText)尚未配置。请在「模型服务」中保存配置。")
            }
            return try profile.recognizer(for: source)
        } catch let error as AudioInputError {
            throw error
        } catch {
            throw AudioInputError("\(source.titleText)的配置无效。请在「模型服务」中重新保存。")
        }
    }

    @MainActor
    static func enhance(
        _ original: String,
        rerecognize: (@MainActor () async throws -> String)?,
        correct: (@MainActor (String) async throws -> String)?
    ) async throws -> Result {
        var candidate: String?
        var failures: [InterfaceText] = []
        if let rerecognize {
            try Task.checkCancellation()
            do {
                let text = preparedTranscript(try await rerecognize())
                guard !text.isEmpty else { throw AudioInputError("未返回文字。", reason: .noSpeech) }
                candidate = text
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let description: InterfaceText = (error as? AudioInputError)?.noSpeech == true
                    ? "未返回文字。" : InterfaceText(error: error)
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
                failures.append("大模型纠错：\(InterfaceText(error: error))")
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
}
