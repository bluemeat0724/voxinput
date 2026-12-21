import AppKit
import Carbon
import Foundation

extension App {
    static func runSettingsUICheck() throws {
        try RecognitionSettings.checkLocalizedLayout()
        try StatusOverlay.textLayoutSelfCheck()
        print("Bilingual settings layout and feedback wrapping checks passed.")
    }

    static func runCommand(_ arguments: [String]) async throws {
        if arguments.count == 2, arguments[1] == "--dictionary-ui-check" {
            try DictionarySettingsView.selfCheck()
            return
        }
        if arguments.count >= 2, arguments[1] == "--property-check" {
            let iterations = arguments.count >= 3 ? (Int(arguments[2]) ?? 1000) : 1000
            let seed = arguments.count >= 4 ? (UInt64(arguments[3]) ?? PropertyAndInvariantChecks.defaultSeed) : PropertyAndInvariantChecks.defaultSeed
            try await PropertyAndInvariantChecks.runAll(iterations: max(1, iterations), seed: seed)
            print("Property-based tests and exhaustive invariant verifiers passed (iterations=\(max(1, iterations)), seed=\(seed)).")
            return
        }
        if arguments.count == 2, arguments[1] == "--benchmark" {
            try await PropertyAndInvariantChecks.runBenchmarks()
            return
        }
        if arguments.count == 2, arguments[1] == "--self-check" {
            try InterfaceLanguage.selfCheck()
            print("Interface language preferences and resources check passed.")
            if Bundle.main.bundleURL.pathExtension == "app" {
                guard let filename = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
                      let url = Bundle.main.url(forResource: filename, withExtension: nil),
                      let icon = NSImage(contentsOf: url), icon.isValid,
                      let template = StatusMenu.idleIcon, template.isTemplate,
                      template.size == NSSize(width: 16, height: 16) else {
                    throw AudioInputError("The app icon or 16 pt menu bar template is missing or invalid.")
                }
                print("App icon and menu bar template check passed.")
            }
            let (started, pending) = AsyncStream<CheckedContinuation<String, Never>>.makeStream()
            let expected = "测试。现在是 9.5 秒。"
            let failedPaste = "测试粘贴失败提示。"
            let pasteError = "Simulated paste failure."
            var inserted: [String] = []
            var reportedError: String?
            var transcripts: [String] = []
            let controller = DictationController(recognize: { samples in
                if samples == [2] { return expected }
                return await withCheckedContinuation { pending.yield($0) }
            }, insert: { text in
                inserted.append(text)
                if text == failedPaste { throw AudioInputError(.verbatim(pasteError)) }
                return .copiedToClipboard
            })
            controller.reportError = { reportedError = $0.localizedDescription }
            controller.transcriptChanged = { transcripts.append($0) }
            guard let cancelled = controller.transcribe([1]) else {
                throw AudioInputError("Self-check could not start recognition.")
            }
            var events = started.makeAsyncIterator()
            guard let lateResult = await events.next() else {
                throw AudioInputError("Self-check did not receive a recognition task.")
            }
            controller.cancel()
            let next = controller.transcribe([2])
            lateResult.resume(returning: "cancelled result")
            await cancelled.value
            await next?.value
            guard inserted == [expected], controller.state == .idle else {
                throw AudioInputError("Dictation did not insert only the unmodified, uncancelled result.")
            }
            print("Cancellation and transcript passthrough check passed.")
            guard let timedOut = controller.transcribe([3]), let result = await events.next() else {
                throw AudioInputError("Self-check could not simulate recognition after recording stopped.")
            }
            // A late Command interruption is only allowed to cancel recording.
            controller.cancel(recordingOnly: true)
            result.resume(returning: failedPaste)
            await timedOut.value
            guard inserted == [expected, failedPaste], reportedError == pasteError, controller.state == .idle else {
                throw AudioInputError("Late Command interruption or paste failure was handled incorrectly.")
            }
            print("Late Command interruption and paste error check passed.")
            reportedError = nil
            guard let silent = controller.transcribe([4]), let silentResult = await events.next() else {
                throw AudioInputError("Self-check could not simulate silent dictation.")
            }
            silentResult.resume(returning: "")
            await silent.value
            guard reportedError == nil, controller.state == .idle else {
                throw AudioInputError("Silent dictation was incorrectly reported as a failure.")
            }
            print("Silent dictation check passed.")
            guard transcripts == [expected, failedPaste] else {
                throw AudioInputError("Dictation did not retain only non-empty transcripts.")
            }
            try await DictationController.selfCheck()
            try EnhancementSettings.selfCheck()
            try CloudProfile.selfCheck()
            try RefineGesture.selfCheck()
            try await RefineTakeStore.selfCheck()
            try await SupplementRecognition.selfCheck()
            try await CorrectionClient.selfCheck()
            try await InsertionSafety.selfCheck()
            try await InsertionSafety.selfCheckDirectedPaste()
            try FeedbackState.selfCheck()
            try RecognitionSettings.selfCheck()
            try GeneralSettingsView.selfCheck()
            print("Live interface language refresh check passed.")
            try await RewriteSelfCheck.run()
            print("Enhancement migration, provider routing, dictionary, Memory, correction fallback, rewrite, and replacement checks passed.")
            try AudioRecorder.selfCheck()
            print("Audio format change and 120-second capture limit checks passed.")
            try await LocalModel.selfCheck()
            if #available(macOS 14, *) { try SenseVoiceCoreML.selfCheck() }
            print("Model download progress and directory reuse check passed.")
            guard HotKey.capturedName(keyCode: UInt16(kVK_Space), flags: [.option, .control, .capsLock])
                    == Configuration.defaultHotKey,
                  HotKey.capturedName(keyCode: UInt16(kVK_ANSI_4), flags: [.command, .shift]) == "shift+cmd+4",
                  HotKey.capturedName(keyCode: UInt16(kVK_ANSI_A), flags: []) == nil,
                  HotKey.capturedName(keyCode: UInt16(kVK_Escape), flags: [.control]) == nil else {
                throw AudioInputError("Shortcut capture returned an unexpected combination.")
            }
            try CommandGesture.selfCheck()
            try await HotKey.selfCheck()
            print("Shortcut capture check passed.")
            try await QwenRecognizer.selfCheck()
            print("Qwen, DeepSeek and Gemini ASR request and response checks passed.")
            try StatusOverlayLayout.selfCheck()
            try StatusOverlay.selfCheck()
            try ScreenGlowPolicy.selfCheck()
            try ScreenGlow.selfCheck()
            try FeedbackPresenter.selfCheck()
            print("Overlay layout and presentation checks passed.")
            try await TextInserter.selfCheck()
            print("Editable input and clipboard fallback check passed.")
            try await AppUpdateClient.selfCheck()
            try AppInstaller.selfCheck()
            print("App version, update check, checksum, and installer checks passed.")
            try await PropertyAndInvariantChecks.runAll(iterations: 100)
            print("Property-based tests and exhaustive invariant verifiers passed.")
            return
        }
        if arguments.count == 4, arguments[1] == "--verify-coreml" {
            guard LocalModel.preferred == .senseVoiceCoreML else {
                throw AudioInputError("Core ML verification requires macOS 14 or later.")
            }
            let model = LocalModel.senseVoiceCoreML
            let directory = try localCommandModel(ProcessInfo.processInfo.environment).1
            let recognizer = LocalRecognizer(kind: model, directory: directory)
            guard let preparation = await recognizer.prepare() else {
                throw AudioInputError("Install SenseVoice Core ML before running this check.")
            }
            let short = try LocalRecognizer.readWAV(arguments[2])
            let long = try LocalRecognizer.readWAV(arguments[3])
            guard long.count == AudioRecorder.sampleRate * AudioRecorder.maxSeconds else {
                throw AudioInputError("Provide an exactly 120-second WAV for the long recording check.")
            }
            var inserted: String?
            var error: String?
            var used: LocalModel?
            let controller = DictationController(recognize: { samples in
                let text = try await recognizer.recognize(samples)
                used = await recognizer.lastModel
                return text
            }, insert: { text in
                inserted = text
                return .copiedToClipboard
            })
            controller.reportError = { error = $0.localizedDescription }
            for (label, samples) in [("first-short", short), ("ready-short", short), ("120s", long)] {
                if label == "ready-short" { await preparation.value }
                let started = ProcessInfo.processInfo.systemUptime
                guard let task = controller.transcribe(samples) else {
                    throw AudioInputError("The dictation controller did not start.")
                }
                await task.value
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                guard let text = inserted, text.contains("你好"), let actual = used, error == nil,
                      label == "first-short" || actual == .senseVoiceCoreML else {
                    throw AudioInputError(.verbatim(error ?? "Core ML verification returned an unexpected transcript or backend."))
                }
                if label == "120s", !text.hasSuffix("你好。") {
                    throw AudioInputError("The 120-second fixture lost its final words.")
                }
                let row = try JSONSerialization.data(withJSONObject: [
                    "test": label, "seconds": elapsed, "model": actual.rawValue, "text": text,
                ])
                FileHandle.standardOutput.write(row + Data([10]))
                inserted = nil
            }
            return
        }
        let command = arguments[1]
        let env = ProcessInfo.processInfo.environment
        if arguments.count >= 3, command == "--transcribe-batch" {
            let (kind, directory) = try localCommandModel(env)
            let recognizer = LocalRecognizer(kind: kind, directory: directory)
            let useITN = env["AUDIO_INPUT_USE_ITN"] != "0"
            for path in arguments.dropFirst(2) {
                let samples = try LocalRecognizer.readWAV(path)
                let start = ProcessInfo.processInfo.systemUptime
                let transcript = try await recognizer.recognize(samples, useITN: useITN)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let actualModel = await recognizer.lastModel ?? kind
                let row = try JSONSerialization.data(withJSONObject: ["path": path, "text": transcript,
                                                                      "seconds": elapsed, "model": actualModel.rawValue])
                FileHandle.standardOutput.write(row + Data([10]))
            }
            return
        }
        guard (3...4).contains(arguments.count), command == "--transcribe" else {
            throw AudioInputError("Usage: VoxInput --transcribe WAV [MODEL_DIRECTORY], --transcribe-batch WAV..., --verify-coreml SHORT_WAV LONG_WAV, --self-check, --settings-ui-check, or --dictionary-ui-check")
        }
        let samples = try LocalRecognizer.readWAV(arguments[2])
        let sourceName = env["AUDIO_INPUT_SOURCE"] ?? "local"
        if arguments.count == 4 || sourceName == "local" {
            let (kind, directory) = try localCommandModel(env, path: arguments.count == 4 ? arguments[3] : nil)
            print(try await LocalRecognizer(kind: kind, directory: directory).recognize(samples, useITN: env["AUDIO_INPUT_USE_ITN"] != "0"))
            return
        }
        let planKey = env["DASHSCOPE_API_KEY_PLAN"]
        let payKey = env["DASHSCOPE_API_KEY"]
        let source: Source
        switch sourceName {
        case Source.deepSeek.rawValue:
            print(try await DeepSeekRecognizer(key: env["DEEPSEEK_API_KEY"] ?? "").recognize(samples))
            return
        case Source.gemini.rawValue:
            print(try await GeminiRecognizer(key: env["GEMINI_API_KEY"] ?? "",
                                             model: env["GEMINI_ASR_MODELS"] ?? GeminiRecognizer.defaultModel).recognize(samples))
            return
        case "qwen": source = payKey?.hasPrefix("sk-sp-") == true ? .plan : .payAsYouGo
        case Source.plan.rawValue: source = .plan
        case Source.payAsYouGo.rawValue: source = .payAsYouGo
        default: throw AudioInputError("Set AUDIO_INPUT_SOURCE to local, plan, pay-as-you-go, deepseek or gemini.")
        }
        let key = source == .plan ? (planKey ?? payKey) : payKey
        let base = env["DASHSCOPE_ASR_BASE_URL"]
            ?? env[source == .plan ? "DASHSCOPE_BASE_URL_PLAN" : "DASHSCOPE_BASE_URL"]
            ?? source.defaultBaseURL
        let recognizer = try QwenRecognizer(source: source, profile: CloudProfile(key: key ?? "", baseURL: base),
                                           model: env["DASHSCOPE_ASR_MODELS"] ?? QwenRecognizer.defaultModel)
        print(try await recognizer.recognize(samples))
    }

    private static func localCommandModel(_ env: [String: String], path: String? = nil) throws -> (LocalModel, URL) {
        let directory = (path ?? env["AUDIO_INPUT_MODEL_DIR"])
            .map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath, isDirectory: true) }
        let kind: LocalModel
        if let name = env["AUDIO_INPUT_LOCAL_MODEL"] {
            guard let selection = LocalModel(rawValue: name), LocalModel.supported.contains(selection) else {
                let names = LocalModel.supported.map(\.rawValue).joined(separator: ", ")
                throw AudioInputError("Set AUDIO_INPUT_LOCAL_MODEL to one of: \(names).")
            }
            kind = selection
        } else if let directory, !LocalModel.preferred.isInstalled(in: directory) {
            kind = .senseVoice
        } else {
            kind = .preferred
        }
        return (kind, directory ?? kind.defaultDirectory)
    }

}
