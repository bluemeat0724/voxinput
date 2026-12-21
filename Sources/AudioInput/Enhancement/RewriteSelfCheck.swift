import AppKit
import Foundation

enum RewriteSelfCheck {
    @MainActor
    static func run() async throws {
        try checkTemplatesAndSettings()
        try checkDoubleTapAndHotKey()
        try checkFocusedTextExtraction()
        try await checkRewriteClient()
        try await checkControllerAndFeedback()
    }

    private static func checkTemplatesAndSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("rewrite-templates.json")

        let initial = try RewriteTemplate.load(from: file)
        guard initial == RewriteTemplate.defaults, initial.count == 3,
              initial.map(\.name) == ["英文翻译中文", "中文翻译英文", "Polish English"] else {
            throw AudioInputError("Missing rewrite template file should load the 3 default templates.")
        }

        var edited = initial
        edited[0].prompt = "自定义英译中提示词。"
        let custom = RewriteTemplate(name: " 提炼要点 ", prompt: " 将内容整理为简短要点。 ", isBuiltIn: false)
        edited.append(custom)
        let saved = try RewriteTemplate.save(edited, to: file)
        let files = FileManager.default
        guard try RewriteTemplate.load(from: file) == saved,
              saved.count == 4,
              saved[3].name == "提炼要点",
              saved[3].prompt == "将内容整理为简短要点。",
              !saved[3].isBuiltIn,
              try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600 else {
            throw AudioInputError("Edited and custom rewrite templates did not save or reload with private permissions.")
        }

        let invalidSets: [[RewriteTemplate]] = [
            [],
            [RewriteTemplate(name: "   ", prompt: "ok")],
            [RewriteTemplate(name: "多行\n名称", prompt: "ok")],
            [RewriteTemplate(name: "空Prompt", prompt: " \n ")],
            [RewriteTemplate(name: "Repeat", prompt: "a"), RewriteTemplate(name: "repeat", prompt: "b")],
            [RewriteTemplate(name: "超长", prompt: String(repeating: "文", count: 30_000))],
        ]
        for invalid in invalidSets {
            guard (try? RewriteTemplate.save(invalid, to: file)) == nil,
                  try RewriteTemplate.load(from: file) == saved else {
                throw AudioInputError("Invalid rewrite template save must fail and preserve the previous file.")
            }
        }

        var reduced = saved
        reduced.remove(at: 1) // Delete built-in #2
        let restored = RewriteTemplate.restoringDefaults(in: reduced)
        guard restored.contains(where: { $0.id == RewriteTemplate.chineseToEnglishID }),
              restored.first(where: { $0.id == RewriteTemplate.englishToChineseID }) == RewriteTemplate.defaults[0],
              restored.contains(where: { $0.id == custom.id }) else {
            throw AudioInputError("Restoring default templates must recover built-ins while preserving custom templates.")
        }

        try Data("corrupt".utf8).write(to: file)
        do {
            _ = try RewriteTemplate.load(from: file)
            throw AudioInputError("Corrupt rewrite template file must fail to load.")
        } catch let error as AudioInputError where error.message.contains("无法读取改写模板配置") {}

        let suite = "local.audio-input.rewrite-check.\(UUID())"
        guard let prefs = UserDefaults(suiteName: suite) else {
            throw AudioInputError("Could not open isolated rewrite preferences.")
        }
        defer { prefs.removePersistentDomain(forName: suite) }

        let defaults = RewriteSettings.load(from: prefs)
        guard defaults.enabled, defaults.shortcut == CommandGesture.Side.left.rawValue,
              defaults.selectedTemplateID == RewriteTemplate.englishToChineseID,
              defaults.providerID == nil else {
            throw AudioInputError("Default rewrite settings did not match expected values.")
        }

        let providerA = CorrectionProvider(kind: .deepSeek, name: "DeepSeek", baseURL: CorrectionProvider.Kind.deepSeek.defaultBaseURL, key: "sk-a")
        let providerB = CorrectionProvider(kind: .gemini, name: "Gemini", baseURL: CorrectionProvider.Kind.gemini.defaultBaseURL, key: "gem-b")
        guard defaults.resolvedProvider(in: [providerA, providerB], fallbackID: providerA.id)?.id == providerA.id else {
            throw AudioInputError("Rewrite provider should fall back to the correction provider when unset.")
        }
        let customSettings = RewriteSettings(
            enabled: false,
            shortcut: CommandGesture.Side.right.rawValue,
            selectedTemplateID: UUID(), // Non-existent template should fall back to first
            providerID: providerB.id
        )
        customSettings.save(in: prefs)
        let reloaded = RewriteSettings.load(from: prefs)
        guard reloaded == customSettings,
              reloaded.resolvedTemplate(in: saved)?.id == saved[0].id,
              reloaded.resolvedProvider(in: [providerA, providerB], fallbackID: providerA.id)?.id == providerB.id else {
            throw AudioInputError("Rewrite settings persistence or fallback resolution failed.")
        }
        guard reloaded.resolvedProvider(in: [providerA], fallbackID: providerA.id) == nil else {
            throw AudioInputError("A removed explicit rewrite provider must not silently substitute another provider.")
        }
    }

    @MainActor
    private static func checkDoubleTapAndHotKey() throws {
        var tap = DoubleTapGesture()
        guard !tap.registerTap(at: 10.0, holdDuration: 0.08),
              tap.registerTap(at: 10.25, holdDuration: 0.09),
              !tap.registerTap(at: 10.40, holdDuration: 0.08) else {
            throw AudioInputError("DoubleTapGesture did not trigger on 2nd tap or wrongly triggered on 3rd tap.")
        }
        tap.reset()
        guard !tap.registerTap(at: 20.0, holdDuration: 0.08),
              !tap.registerTap(at: 20.5, holdDuration: 0.08) else {
            throw AudioInputError("DoubleTapGesture must not trigger outside the double-tap window.")
        }
        tap.reset()
        guard !tap.registerTap(at: 30.0, holdDuration: 0.5),
              !tap.registerTap(at: 30.2, holdDuration: 0.08) else {
            throw AudioInputError("A long Command hold must not count as the first tap of a double-tap.")
        }

        let leftDown = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x08)
        let rightDown = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x10)
        let leftKey = CommandGesture.Side.left.keyCode
        let rightKey = CommandGesture.Side.right.keyCode

        var clock = 100.0
        var dictationEvents: [Bool] = []
        var rewriteCount = 0
        let hotKey = HotKey(
            testingSide: .right,
            rewriteSide: .left,
            holdCommand: false,
            changed: { dictationEvents.append($0) },
            rewriteTriggered: { rewriteCount += 1 },
            now: { clock }
        )

        // Double-tap Left Command triggers rewrite without touching dictation.
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.08
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        clock += 0.15
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.07
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        guard rewriteCount == 1, dictationEvents.isEmpty else {
            throw AudioInputError("Double-tapping Left Command did not trigger rewrite independently.")
        }

        // Intervening Right Command tap resets rewrite double-tap and triggers dictation normally.
        clock += 1.0
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        clock += 0.08
        hotKey.handleCommandFlagsChanged(keyCode: rightKey, flags: rightDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: rightKey, flags: [])
        clock += 0.08
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        guard rewriteCount == 1, dictationEvents == [true, false] else {
            throw AudioInputError("Opposite Command tap must reset rewrite double-tap while triggering dictation.")
        }

        // Interruption (e.g. Cmd+C or click) resets pending rewrite double-tap.
        clock += 1.0
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        hotKey.interruptCommandGesture()
        clock += 0.10
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        guard rewriteCount == 1 else {
            throw AudioInputError("Interrupted Command gesture must reset rewrite double-tap.")
        }

        // rewriteAllowed == false blocks trigger.
        hotKey.rewriteAllowed = { false }
        clock += 1.0
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        clock += 0.10
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
        clock += 0.05
        hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
        guard rewriteCount == 1 else {
            throw AudioInputError("Disallowed rewrite state must not trigger rewrite.")
        }

        guard HotKey.canonicalName("LEFT-COMMAND") == "left-command",
              HotKey.canonicalName("opt+ctrl+space") == "ctrl+opt+space" else {
            throw AudioInputError("HotKey canonicalName normalization failed.")
        }
    }

    @MainActor
    private static func checkFocusedTextExtraction() throws {
        func resolve(
            value: String?, selection: NSRange? = nil,
            placeholder: String? = nil, classes: [String] = [],
            maxBytes: Int = CorrectionClient.textLimit
        ) -> Result<(text: String, range: NSRange, isSelection: Bool), FocusedTextFailure> {
            TextInserter.resolveFocusedText(
                value: value, selection: selection,
                placeholder: { placeholder }, domClasses: { classes }, maxBytes: maxBytes
            )
        }

        guard case .failure(.unreadableInput) = resolve(value: nil),
              case .failure(.emptyInput) = resolve(value: " \n\t "),
              case .failure(.emptyInput) = resolve(value: "Ask anything", classes: ["ql-editor", "ql-blank"]),
              case .failure(.emptyInput) = resolve(value: "请输入内容", selection: NSRange(location: 0, length: 0), placeholder: "请输入内容") else {
            throw AudioInputError("Empty, unreadable, or placeholder-only inputs were not rejected.")
        }

        // Full field extraction when selection is collapsed.
        let fullText = "你好🎉世界"
        guard case .failure(.unreadableInput) = resolve(value: fullText),
              case .failure(.unreadableInput) = resolve(value: fullText, selection: NSRange(location: 7, length: 0)),
              case .failure(.unreadableInput) = resolve(value: fullText, selection: NSRange(location: 2, length: 8)),
              case .failure(.unreadableInput) = resolve(value: fullText, selection: NSRange(location: 2, length: 1)) else {
            throw AudioInputError("An unreadable or invalid selection must never expand to the whole field.")
        }
        guard case .success(let whole) = resolve(value: fullText, selection: NSRange(location: 2, length: 0)),
              whole.text == fullText,
              whole.range == NSRange(location: 0, length: 6),
              !whole.isSelection else {
            throw AudioInputError("Whole-field extraction did not return exact UTF-16 range.")
        }

        // Selection extraction with emoji UTF-16 length.
        let selectionRange = NSRange(location: 2, length: 3) // "🎉世"
        guard case .success(let selected) = resolve(value: fullText, selection: selectionRange),
              selected.text == "🎉世",
              selected.range == selectionRange,
              selected.isSelection else {
            throw AudioInputError("Selection extraction did not respect UTF-16 boundaries.")
        }

        // Whitespace-only selection.
        guard case .failure(.emptySelection) = resolve(value: "hello   world", selection: NSRange(location: 5, length: 3)) else {
            throw AudioInputError("Whitespace-only selection must be rejected as emptySelection.")
        }

        // Size limit check.
        guard case .failure(.textTooLong) = resolve(value: "abcdefghij", selection: NSRange(location: 0, length: 0), maxBytes: 5) else {
            throw AudioInputError("Oversized input must be rejected before calling the rewrite model.")
        }
    }

    private static func checkRewriteClient() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RewriteURLFixture.self]
        let session = URLSession(configuration: config)

        let deepSeek = CorrectionProvider(kind: .deepSeek, name: "DeepSeek",
                                          baseURL: CorrectionProvider.Kind.deepSeek.defaultBaseURL, key: "sk-rewrite")
        let gemini = CorrectionProvider(kind: .gemini, name: "Gemini",
                                        baseURL: CorrectionProvider.Kind.gemini.defaultBaseURL, key: "gem-rewrite")
        let prompt = "Translate English to Chinese."
        let sourceText = "Hello world"

        let dsResult = try await CorrectionClient(provider: deepSeek, session: session)
            .rewrite(sourceText, templatePrompt: prompt)
        guard dsResult == "你好世界" else {
            throw AudioInputError("OpenAI-compatible rewrite client did not parse expected JSON text.")
        }

        let gemResult = try await CorrectionClient(provider: gemini, session: session)
            .rewrite(sourceText, templatePrompt: prompt)
        guard gemResult == "你好，世界" else {
            throw AudioInputError("Gemini rewrite client did not parse expected JSON text.")
        }

        do {
            _ = try await CorrectionClient(provider: deepSeek, session: session).rewrite(sourceText, templatePrompt: "   ")
            throw AudioInputError("Empty rewrite prompt must be rejected locally.")
        } catch let error as AudioInputError where error.message.contains("Prompt 不能为空") {}
    }

    @MainActor
    private static func checkControllerAndFeedback() async throws {
        let controller = DictationController(recognize: { _ in "" }, insert: { _ in .copiedToClipboard })
        let (started, yieldStart) = AsyncStream<CheckedContinuation<String, Never>>.makeStream()
        var appliedValues: [String] = []
        guard let task = controller.rewrite(run: {
            await withCheckedContinuation { yieldStart.yield($0) }
        }, apply: { value in
            appliedValues.append(value)
        }) else {
            throw AudioInputError("Could not start rewrite task on idle controller.")
        }
        var iterator = started.makeAsyncIterator()
        guard let continuation = await iterator.next() else {
            throw AudioInputError("Rewrite task did not enter run closure.")
        }
        guard controller.state == .rewriting,
              RefineGesture.decision(mode: .toggle, state: controller.state, refinable: true, pressed: true, awaitingSecondPress: false) == .ignore else {
            throw AudioInputError("Controller state during rewrite must block dictation gestures.")
        }
        controller.cancel()
        continuation.resume(returning: "late rewritten text")
        await task.value
        guard appliedValues.isEmpty, controller.state == .idle, !controller.isWriting else {
            throw AudioInputError("Cancelled rewrite task must discard late result and return to idle.")
        }

        let rewritingKind = FeedbackKind.rewriting(templateName: "英文翻译中文")
        guard FeedbackState.title(for: rewritingKind) == "正在改写 · 英文翻译中文",
              rewritingKind.isInProgress,
              FeedbackState.dismissPolicy(for: rewritingKind) == .none,
              StatusOverlayLayout.showsIndeterminateProgress(rewritingKind, reduceMotion: false),
              !StatusOverlayLayout.showsIndeterminateProgress(rewritingKind, reduceMotion: true),
              FeedbackState.title(for: .rewriteUnchanged) == "内容无需修改",
              FeedbackState.title(for: .rewriteSkipped(.focusChanged)) == "未替换",
              FeedbackState.detail(for: .rewriteSkipped(.focusChanged)) == "无法确认原输入框焦点" else {
            throw AudioInputError("Rewrite feedback states or spinner policies were incorrect.")
        }
    }
}

private final class RewriteURLFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let bodyData = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        } ?? Data()
        let bodyString = String(decoding: bodyData, as: UTF8.self)
        let isGemini = url.host == "generativelanguage.googleapis.com"
        let validPayload = bodyString.contains("Translate English to Chinese.") && bodyString.contains("Hello world")
        let responseJSON: String
        let status: Int
        if !validPayload {
            status = 400
            responseJSON = "{}"
        } else if isGemini {
            status = 200
            responseJSON = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{\"text\":\"你好，世界\"}"}]}}]}"#
        } else {
            status = 200
            responseJSON = #"{"choices":[{"finish_reason":"stop","message":{"content":"{\"text\":\"你好世界\"}"}}]}"#
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseJSON.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
