import Foundation

enum FeedbackWriting: Equatable {
    case submittingPaste
    case confirmingReplace

    var title: InterfaceText {
        switch self {
        case .submittingPaste: "正在输入"
        case .confirmingReplace: "正在替换"
        }
    }
}

enum FeedbackKind: Equatable {
    case hidden
    case recording
    case preparingModel(modelTitle: String, slow: Bool = false)
    case recognizing(sourceTitle: InterfaceText, uploading: Bool)
    case refining(serviceTitle: InterfaceText)
    case correcting(modelTitle: String)
    case rewriting(templateName: InterfaceText)
    case writing(FeedbackWriting)
    case pasted
    case copiedToClipboard
    case pasteSubmitted
    case insertionUnverified
    case cancelled
    case supplementUnchanged
    case supplementReplaced
    case supplementSubmitted
    case supplementSkipped(ReplacementFailure)
    case rewriteUnchanged
    case rewriteSkipped(ReplacementFailure)
    case notice(title: InterfaceText, detail: InterfaceText?, blocking: Bool)

    var isInProgress: Bool {
        switch self {
        case .recording, .preparingModel, .recognizing, .refining, .correcting, .rewriting, .writing: true
        default: false
        }
    }

    var isBlocking: Bool {
        if case .notice(_, _, let blocking) = self { return blocking }
        return false
    }
}

enum FeedbackDismiss: Equatable {
    case none
    case auto(TimeInterval)
}

struct FeedbackSnapshot: Equatable {
    var generation: UInt64
    var kind: FeedbackKind
    var recordingStartedAt: TimeInterval?
    var copyText: String?

    static let hidden = FeedbackSnapshot(generation: 0, kind: .hidden, recordingStartedAt: nil, copyText: nil)

    var allowsCopy: Bool { false }

    var elapsedText: String? {
        guard kind == .recording, let start = recordingStartedAt else { return nil }
        return FeedbackState.formatElapsed(ProcessInfo.processInfo.systemUptime - start)
    }

    var menuTitle: String {
        let title = FeedbackState.title(for: kind)
        if let elapsedText { return "\(title) \(elapsedText)" }
        return title
    }
    var cardTitle: String { FeedbackState.title(for: kind) }
    var cardDetail: String? { FeedbackState.detail(for: kind) }
    var accessibilityLabel: String {
        if kind == .recording, let elapsedText {
            return localized("\(cardTitle)，已录 \(elapsedText)")
        }
        if let detail = cardDetail { return localized("\(cardTitle)。\(detail)") }
        return cardTitle
    }

    var symbolName: String { FeedbackState.symbolName(for: kind) }

    var dismissPolicy: FeedbackDismiss { FeedbackState.dismissPolicy(for: kind) }
}

enum FeedbackState {
    static let shortSuccessDuration: TimeInterval = 2
    static let cancelledDuration: TimeInterval = 2
    static let softNoticeDuration: TimeInterval = 4

    static func title(for kind: FeedbackKind) -> String { titleText(for: kind).string }

    static func titleText(for kind: FeedbackKind) -> InterfaceText {
        switch kind {
        case .hidden: "空闲"
        case .recording: "正在录音"
        case .preparingModel: "正在准备模型"
        case .recognizing(let sourceTitle, let uploading):
            if uploading, !sourceTitle.string.isEmpty {
                "正在识别 · \(sourceTitle)"
            } else {
                "正在识别"
            }
        case .refining(let serviceTitle):
            serviceTitle.string.isEmpty ? "正在云端重识别" : "正在云端重识别 · \(serviceTitle)"
        case .correcting(let modelTitle): "正在纠错 · \(modelTitle)"
        case .rewriting(let templateName):
            templateName.string.isEmpty ? "正在改写" : "正在改写 · \(templateName)"
        case .writing(let writing): writing.title
        case .pasted: "已输入"
        case .copiedToClipboard: "已复制到剪贴板"
        case .pasteSubmitted: "已提交输入"
        case .insertionUnverified: "已提交输入"
        case .cancelled: "已取消"
        case .supplementUnchanged: "识别结果一致"
        case .supplementReplaced: "已替换"
        case .supplementSubmitted: "已提交替换"
        case .supplementSkipped: "未替换"
        case .rewriteUnchanged: "内容无需修改"
        case .rewriteSkipped: "未替换"
        case .notice(let title, _, _): title
        }
    }

    static func errorTitle(for reason: AudioInputError.Reason) -> InterfaceText {
        switch reason {
        case .failure: "识别失败"
        case .microphone: "需要麦克风权限"
        case .accessibility: "需要辅助功能权限"
        case .noSpeech: "未识别到语音"
        }
    }

    static func detail(for kind: FeedbackKind) -> String? {
        switch kind {
        case .preparingModel(_, true):
            localized("首次编译本地模型，请稍候")
        case .recognizing(_, true), .refining:
            localized("正在上传")
        case .supplementSkipped(let reason), .rewriteSkipped(let reason):
            reason.message
        default:
            nil
        }
    }

    static func dismissPolicy(for kind: FeedbackKind) -> FeedbackDismiss {
        switch kind {
        case .hidden, .recording, .preparingModel, .recognizing, .refining, .correcting, .rewriting, .writing:
            .none
        case .notice(_, _, true), .supplementSkipped, .rewriteSkipped:
            .auto(softNoticeDuration)
        case .notice, .cancelled:
            .auto(cancelledDuration)
        default:
            .auto(shortSuccessDuration)
        }
    }

    /// In-progress or blocking notices cover a previous result. A newer generation
    /// must not be replaced by a late callback from an older session.
    static func canPresent(_ next: FeedbackKind, replacing current: FeedbackKind, nextGeneration: UInt64, currentGeneration: UInt64) -> Bool {
        if nextGeneration > currentGeneration { return true }
        if nextGeneration < currentGeneration { return false }
        if next.isInProgress || next.isBlocking { return true }
        if current.isInProgress { return !next.isInProgress }
        if current.isBlocking, !next.isBlocking, !next.isInProgress { return false }
        return true
    }

    static func shouldShowRecordingFeedback(awaitingSecondPress: Bool) -> Bool {
        !awaitingSecondPress
    }

    static func recognizingKind(source: Configuration.Source, localModelTitle: String? = nil) -> FeedbackKind {
        if source == .local {
            return .recognizing(sourceTitle: .verbatim(localModelTitle ?? ""), uploading: false)
        }
        return .recognizing(sourceTitle: source.titleText, uploading: true)
    }

    static func formatElapsed(_ seconds: TimeInterval, limit: Int = AudioRecorder.maxSeconds) -> String {
        let cap = max(0, limit)
        let clamped: Int
        if !seconds.isFinite || seconds <= 0 {
            clamped = 0
        } else if seconds >= Double(cap) {
            clamped = cap
        } else {
            clamped = Int(seconds.rounded(.towardZero))
        }
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    static func symbolName(for kind: FeedbackKind) -> String {
        switch kind {
        case .hidden, .recording: "mic"
        case .preparingModel: "hourglass"
        case .recognizing(_, let uploading): uploading ? "arrow.up.icloud" : "text.alignleft"
        case .refining: "arrow.triangle.2.circlepath"
        case .correcting: "text.magnifyingglass"
        case .rewriting: "wand.and.stars"
        case .writing(.submittingPaste): "text.cursor"
        case .writing(.confirmingReplace): "pencil"
        case .pasted, .supplementReplaced, .supplementUnchanged, .rewriteUnchanged: "checkmark.circle"
        case .copiedToClipboard: "doc.on.clipboard"
        case .pasteSubmitted, .insertionUnverified, .supplementSubmitted: "text.cursor"
        case .supplementSkipped, .rewriteSkipped: "minus.circle"
        case .cancelled: "xmark.circle"
        case .notice(_, _, let blocking): blocking ? "exclamationmark.circle" : "info.circle"
        }
    }

    static func refiningKind(serviceTitle: String?) -> FeedbackKind {
        .refining(serviceTitle: .verbatim(serviceTitle ?? ""))
    }

    static func selfCheck() throws {
        func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
            guard actual == expected else { throw AudioInputError(.verbatim(message)) }
        }

        try expect(title(for: .recording), "正在录音", "Recording title was wrong.")
        try expect(symbolName(for: .recording), "mic",
                   "Recording should use a neutral microphone symbol, not a level meter.")
        try expect(title(for: .preparingModel(modelTitle: "SenseVoice Small · Core ML INT8")), "正在准备模型",
                   "Model preparation should be a dedicated status, not a fake percentage.")
        try expect(detail(for: .preparingModel(modelTitle: "SenseVoice Small · Core ML INT8")), nil,
                   "Preparation should stay a short status without extra explanation.")
        try expect(detail(for: .preparingModel(modelTitle: "SenseVoice Small · Core ML INT8", slow: true)),
                   "首次编译本地模型，请稍候",
                   "Slow Core ML compilation should explain the delay to the user.")
        try expect(symbolName(for: .preparingModel(modelTitle: "SenseVoice Small · Core ML INT8")), "hourglass",
                   "Model preparation should use a distinct symbol.")
        try expect(title(for: .recognizing(sourceTitle: "SenseVoice Small · Core ML INT8", uploading: false)), "正在识别",
                   "Local recognition should use a short status title.")
        try expect(detail(for: .recognizing(sourceTitle: "SenseVoice Small · Core ML INT8", uploading: false)), nil,
                   "Local recognition should not add a model subtitle or upload claim.")
        try expect(symbolName(for: .recognizing(sourceTitle: "SenseVoice Small · Core ML INT8", uploading: false)),
                   "text.alignleft", "Local recognition must not use a waveform or volume symbol.")
        try expect(title(for: .recognizing(sourceTitle: "DeepSeek ASR", uploading: true)),
                   "正在识别 · DeepSeek ASR", "Cloud recognition should include the service name.")
        try expect(detail(for: .recognizing(sourceTitle: "DeepSeek ASR", uploading: true)), "正在上传",
                   "A cloud recognition should briefly mark that audio is being uploaded.")
        try expect(symbolName(for: .recognizing(sourceTitle: "DeepSeek ASR", uploading: true)), "arrow.up.icloud",
                   "Cloud recognition should use an upload symbol rather than a volume meter.")
        try expect(formatElapsed(0), "0:00", "Elapsed formatting should start at 0:00.")
        try expect(formatElapsed(9.9), "0:09", "Elapsed formatting should use whole seconds.")
        try expect(formatElapsed(75), "1:15", "Elapsed formatting should include minutes.")
        try expect(formatElapsed(130), "2:00", "Elapsed formatting should stop at the recording cap.")
        try expect(title(for: .supplementUnchanged).contains("优化"), false,
                   "Identical supplement results must not be described as a successful optimization.")
        try expect(title(for: .writing(.submittingPaste)), "正在输入",
                   "Paste-in-flight copy was wrong.")
        try expect(title(for: .writing(.confirmingReplace)), "正在替换",
                   "Replace-in-flight copy was wrong.")
        try expect(title(for: .writing(.submittingPaste)).contains("已输入"), false,
                   "Submitting a paste must not be described as confirmed.")
        try expect(symbolName(for: .writing(.submittingPaste)), "text.cursor",
                   "Submitting a paste should use a text-insertion symbol.")
        try expect(symbolName(for: .writing(.confirmingReplace)), "pencil",
                   "Confirming a replacement should use a distinct symbol.")
        try expect(symbolName(for: .refining(serviceTitle: "DeepSeek ASR")), "arrow.triangle.2.circlepath",
                   "Supplement recognition should keep a distinct in-progress symbol.")
        try expect(title(for: refiningKind(serviceTitle: "DeepSeek ASR")),
                   "正在云端重识别 · DeepSeek ASR", "Supplement progress should include the service name.")
        try expect(detail(for: refiningKind(serviceTitle: nil)), "正在上传",
                   "Supplement recognition should briefly mark that audio is being uploaded.")
        try expect(title(for: .correcting(modelTitle: "model-a")), "正在纠错 · model-a",
                   "Correction progress should name the chosen model.")
        try expect(dismissPolicy(for: .correcting(modelTitle: "model-a")), .none,
                   "Correction progress should stay visible until the stage ends.")
        try expect(title(for: .pasted), "已输入", "Confirmed paste copy was wrong.")
        try expect(title(for: .copiedToClipboard), "已复制到剪贴板",
                   "Clipboard-only insertion must not be described as pasted or tell the user to paste.")
        try expect(title(for: .pasteSubmitted), "已提交输入",
                   "A posted but unconfirmed paste should not be described as confirmed or as a failure.")
        try expect(title(for: .pasteSubmitted).contains("已输入") && title(for: .pasteSubmitted) != "已提交输入", false,
                   "Submitted paste must not use the confirmed-paste wording.")
        try expect(title(for: .supplementUnchanged), "识别结果一致",
                   "Identical results should be a short fact, not an instruction.")
        try expect(title(for: .supplementReplaced), "已替换",
                   "A verified replacement should use the confirmed short wording.")
        try expect(title(for: .supplementSubmitted), "已提交替换",
                   "An issued but unconfirmed replacement must not be called confirmed or a failure warning.")
        let skipped: FeedbackKind = .supplementSkipped(.selectionUnconfirmed)
        try expect(title(for: skipped), "未替换",
                   "A replacement that was not issued should not be called confirmed.")
        try expect(detail(for: skipped), "原文选区未确认",
                   "A skipped replacement should show the reason in the overlay.")

        let kinds: [FeedbackKind] = [
            .pasted, .copiedToClipboard, .pasteSubmitted, .insertionUnverified, .cancelled,
            .supplementUnchanged, .supplementReplaced, .supplementSubmitted, skipped,
            .notice(title: "识别失败", detail: "请检查原文", blocking: false),
        ]
        for kind in kinds {
            let text = title(for: kind) + (detail(for: kind) ?? "")
            try expect(text.contains("请检查") || text.contains("请自行") || text.contains("可复制") || text.contains("点击"),
                       false, "Terminal copy must not include operational reminders: \(title(for: kind))")
            try expect(FeedbackSnapshot(generation: 1, kind: kind, recordingStartedAt: nil, copyText: "新结果").allowsCopy,
                       false, "The overlay must not offer a copy button.")
            guard case .auto = dismissPolicy(for: kind) else {
                throw AudioInputError("Terminal states must auto-dismiss: \(title(for: kind))")
            }
        }
        try expect(dismissPolicy(for: .recording), .none, "In-progress states stay until the state changes.")
        try expect(dismissPolicy(for: .pasted), .auto(shortSuccessDuration), "Short successes should auto-dismiss.")
        try expect(dismissPolicy(for: .cancelled), .auto(cancelledDuration), "Cancellation should auto-dismiss.")
        try expect(dismissPolicy(for: .supplementSubmitted), .auto(shortSuccessDuration),
                   "Unconfirmed issued writes should auto-dismiss, not persist as a warning.")
        try expect(dismissPolicy(for: skipped), .auto(softNoticeDuration),
                   "A skipped replacement should allow time to read the reason and auto-dismiss.")
        try expect(dismissPolicy(for: .notice(title: "需要麦克风权限", detail: nil, blocking: true)), .auto(softNoticeDuration),
                   "Error notices should auto-dismiss after a slightly longer interval, not persist.")
        try expect(dismissPolicy(for: .notice(title: "已取消", detail: nil, blocking: false)), .auto(cancelledDuration),
                   "Soft notices should auto-dismiss.")

        try expect(shouldShowRecordingFeedback(awaitingSecondPress: true), false,
                   "The 300 ms disambiguation window must not show a recording overlay.")
        try expect(shouldShowRecordingFeedback(awaitingSecondPress: false), true,
                   "A real recording should be allowed to show feedback.")

        try expect(canPresent(.recording, replacing: .pasted, nextGeneration: 2, currentGeneration: 1), true,
                   "A new recording should cover a previous result card.")
        try expect(canPresent(.pasted, replacing: .recording, nextGeneration: 1, currentGeneration: 2), false,
                   "A late result from an older session must not restore an old card.")
        try expect(canPresent(.pasted, replacing: .writing(.submittingPaste), nextGeneration: 3, currentGeneration: 3), true,
                   "The current session may replace in-progress writing with its result.")
        try expect(canPresent(.copiedToClipboard, replacing: .notice(title: "需要麦克风权限", detail: nil, blocking: true),
                             nextGeneration: 4, currentGeneration: 4), false,
                   "A non-blocking result must not cover a same-session blocking notice.")
        try expect(canPresent(.notice(title: "需要麦克风权限", detail: nil, blocking: true),
                             replacing: .recording, nextGeneration: 5, currentGeneration: 5), true,
                   "A blocking notice may cover in-progress feedback.")

        let snapshot = FeedbackSnapshot(generation: 1, kind: skipped, recordingStartedAt: nil, copyText: "新结果")
        try expect(snapshot.accessibilityLabel, "未替换。原文选区未确认",
                   "The replacement reason should be accessible with the status title.")
        try expect(snapshot.allowsCopy, false, "The overlay must not offer a copy action; last results stay in the menu.")
    }
}
