import AppKit
@preconcurrency import ApplicationServices
import AVFoundation
import Carbon
import os

@main
@MainActor
final class App: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "local.audio-input", category: "dictation")
    private var controller: DictationController?
    private var shortcut: HotKey?
    private var statusMenu: StatusMenu?
    private typealias Source = Configuration.Source
    private let preferences = UserDefaults.standard
    private var modelDirectory = Configuration.modelDirectory
    private lazy var localModel = SenseVoiceRecognizer(directory: modelDirectory)
    private static let modelDirectoryKey = "senseVoiceModelDirectory"
    private static let senseVoiceITNKey = "senseVoiceUseITN"
    private var settings: RecognitionSettings?
    private var source = Source.local
    private var mode = Configuration.Mode.toggle
    private var cloudReady = false
    private var quitAfterWriting = false

    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count > 1 {
            Task {
                do {
                    try await runCommand(arguments)
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                    exit(EXIT_FAILURE)
                }
            }
            dispatchMain()
        }
        let app = NSApplication.shared
        app.mainMenu = makeMainMenu()
        let delegate = App()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }

    static func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu(title: "AudioInput")
        appMenu.addItem(withTitle: "退出 AudioInput", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        return menu
    }

    private static func runCommand(_ arguments: [String]) async throws {
        if arguments.count == 2, arguments[1] == "--self-check" {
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
            let controller = DictationController(recognize: { samples in
                if samples == [2] { return expected }
                return await withCheckedContinuation { pending.yield($0) }
            }, insert: { text in
                inserted.append(text)
                if text == failedPaste { throw AudioInputError(pasteError) }
            })
            controller.reportError = { reportedError = $0 }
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
            try await TextInserter.selfCheck()
            print("Editable input and clipboard fallback check passed.")
            try AudioRecorder.selfCheck()
            print("Audio format change check passed.")
            try await SenseVoiceModel.selfCheck()
            print("Model download progress and directory reuse check passed.")
            guard HotKey.capturedName(keyCode: UInt16(kVK_Space), flags: [.option, .control, .capsLock])
                    == Configuration.defaultHotKey,
                  HotKey.capturedName(keyCode: UInt16(kVK_ANSI_4), flags: [.command, .shift]) == "shift+cmd+4",
                  HotKey.capturedName(keyCode: UInt16(kVK_ANSI_A), flags: []) == nil,
                  HotKey.capturedName(keyCode: UInt16(kVK_Escape), flags: [.control]) == nil else {
                throw AudioInputError("Shortcut capture returned an unexpected combination.")
            }
            try CommandGesture.selfCheck()
            print("Shortcut capture check passed.")
            try await QwenRecognizer.selfCheck()
            print("Qwen and DeepSeek request and response checks passed.")
            return
        }
        guard (3...4).contains(arguments.count), arguments[1] == "--transcribe" else {
            throw AudioInputError("Usage: AudioInput --transcribe WAV [MODEL_DIRECTORY] or AudioInput --self-check")
        }
        let samples = try SenseVoiceRecognizer.readWAV(arguments[2])
        let env = ProcessInfo.processInfo.environment
        let sourceName = env["AUDIO_INPUT_SOURCE"] ?? "local"
        if arguments.count == 4 || sourceName == "local" {
            let path = arguments.count == 4 ? arguments[3] : env["AUDIO_INPUT_MODEL_DIR"]
            let directory = path.map { URL(fileURLWithPath: NSString(string: $0).expandingTildeInPath) }
                ?? Configuration.modelDirectory
            print(try await SenseVoiceRecognizer(directory: directory).recognize(samples))
            return
        }
        let planKey = env["DASHSCOPE_API_KEY_PLAN"]
        let payKey = env["DASHSCOPE_API_KEY"]
        let source: Source
        switch sourceName {
        case Source.deepSeek.rawValue:
            print(try await DeepSeekRecognizer(key: env["DEEPSEEK_API_KEY"] ?? "").recognize(samples))
            return
        case "qwen": source = payKey?.hasPrefix("sk-sp-") == true ? .plan : .payAsYouGo
        case Source.plan.rawValue: source = .plan
        case Source.payAsYouGo.rawValue: source = .payAsYouGo
        default: throw AudioInputError("Set AUDIO_INPUT_SOURCE to local, plan, pay-as-you-go or deepseek.")
        }
        let key = source == .plan ? (planKey ?? payKey) : payKey
        let base = env["DASHSCOPE_ASR_BASE_URL"]
            ?? env[source == .plan ? "DASHSCOPE_BASE_URL_PLAN" : "DASHSCOPE_BASE_URL"]
            ?? source.defaultBaseURL
        let recognizer = try QwenRecognizer(source: source, profile: CloudProfile(key: key ?? "", baseURL: base),
                                           model: env["DASHSCOPE_ASR_MODELS"] ?? QwenRecognizer.defaultModel)
        print(try await recognizer.recognize(samples))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            source = Source(rawValue: preferences.string(forKey: "source") ?? "") ?? .local
            mode = Configuration.Mode(rawValue: preferences.string(forKey: "mode") ?? "") ?? .toggle
            if let path = preferences.string(forKey: Self.modelDirectoryKey), path.hasPrefix("/") {
                modelDirectory = URL(fileURLWithPath: path, isDirectory: true)
            }
            preferences.register(defaults: [Self.senseVoiceITNKey: true])
            let inserter = TextInserter()
            let controller = DictationController(recognize: localRecognition, insert: inserter.insert)
            var recordingMode = mode
            let shortcut = try HotKey(changed: { [weak self, weak controller] pressed in
                guard let self, let controller else { return }
                if controller.state == .recording {
                    if pressed == (recordingMode == .toggle) { controller.stop() }
                } else if pressed && controller.state == .idle {
                    if self.statusMenu?.editingShortcut == true {
                        self.statusMenu?.previewActiveShortcut()
                        return
                    }
                    guard self.settings?.isEditing != true else { return }
                    if self.source == .local && !SenseVoiceModel.isInstalled(in: self.modelDirectory) {
                        self.openSettings(.local)
                        return
                    }
                    if self.source != .local && !self.cloudReady {
                        self.openSettings(self.source, selectAfterSave: true)
                        return
                    }
                    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                        self.reportError("请在系统设置中允许 AudioInput 访问麦克风。")
                        return
                    }
                    recordingMode = self.mode
                    self.statusMenu?.setError(nil)
                    controller.start()
                    if controller.state == .recording { inserter.prepareFocusedApplication() }
                }
            }, cancel: { [weak controller] in controller?.cancel() },
               interruptRecording: { [weak controller] in controller?.cancel(recordingOnly: true) })
            shortcut.holdCommand = mode == .hold
            shortcut.commandAllowed = { [weak self, weak controller] in
                guard let self, let controller else { return false }
                return self.statusMenu?.editingShortcut != true && self.settings?.isEditing != true
                    && (controller.state == .idle || controller.state == .recording)
            }
            self.controller = controller
            self.shortcut = shortcut
            let statusMenu = StatusMenu(selectSource: { [weak self] source in
                try self?.selectSource(source)
            }, editRecognition: { [weak self] in
                if let self { self.openSettings(self.source) }
            }, changeShortcut: { [weak self, weak controller, weak shortcut] value in
                guard let self, let shortcut, controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                try shortcut.setShortcut(value, requestPermission: true)
                self.preferences.set(shortcut.name, forKey: "hotKey")
                self.log.info("Shortcut: \(shortcut.name, privacy: .public).")
                self.refreshMenu()
            })
            self.statusMenu = statusMenu
            do { try shortcut.setShortcut(preferences.string(forKey: "hotKey") ?? Configuration.defaultHotKey) }
            catch { reportError(error.localizedDescription) }
            if source != .local {
                do {
                    if let profile = try CloudProfile.load(source) {
                        applySource(source, cloud: try profile.recognizer(for: source))
                    } else {
                        reportError("请在服务设置中配置\(source.title)。")
                    }
                } catch { reportError(error.localizedDescription) }
            }
            refreshMenu()
            controller.stateChanged = { [weak self, weak shortcut] state in
                self?.log.info("State: \(state.rawValue, privacy: .public)")
                self?.refreshMenu()
                if let status = shortcut?.setCancelEnabled(state == .recording || state == .recognizing),
                   status != noErr {
                    self?.log.error("Could not register Esc (\(status)).")
                }
                if state == .idle, let self, self.quitAfterWriting {
                    self.quitAfterWriting = false
                    NSApp.terminate(nil)
                }
            }
            controller.reportError = { [weak self] message in self?.reportError(message) }
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) {
                log.error("Grant AudioInput Accessibility access to paste into other apps.")
            } else {
                log.info("Accessibility access granted.")
            }
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                Task {
                    if !(await AVCaptureDevice.requestAccess(for: .audio)) {
                        log.error("Microphone access denied.")
                    }
                }
            }
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(cancelSession), name: .init("com.apple.screenIsLocked"), object: nil
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(cancelSession), name: NSWorkspace.willSleepNotification, object: nil
            )
            log.info("Ready. Source: \(self.source.rawValue, privacy: .public). Shortcut: \(shortcut.name, privacy: .public).")
        } catch {
            log.error("\(error.localizedDescription, privacy: .public)")
            NSApplication.shared.terminate(nil)
        }
    }

    private func selectSource(_ source: Source) throws {
        guard controller?.state == .idle else { return }
        if source == .local {
            applySource(.local)
            if !SenseVoiceModel.isInstalled(in: modelDirectory) { openSettings(.local) }
        } else if source != self.source || !cloudReady {
            guard let profile = try CloudProfile.load(source) else {
                openSettings(source, selectAfterSave: true)
                return
            }
            applySource(source, cloud: try profile.recognizer(for: source))
        }
    }

    private var localRecognition: ([Float]) async throws -> String {
        { [localModel, preferences] samples in
            try await localModel.recognize(samples, useITN: preferences.bool(forKey: Self.senseVoiceITNKey))
        }
    }

    private func applySource(_ source: Source, cloud: (([Float]) async throws -> String)? = nil) {
        controller?.recognize = cloud ?? localRecognition
        cloudReady = cloud != nil
        self.source = source
        preferences.set(source.rawValue, forKey: "source")
        statusMenu?.setError(nil)
        log.info("Recognition source: \(source.rawValue, privacy: .public).")
        refreshMenu()
    }

    private func openSettings(_ source: Source, selectAfterSave: Bool = false) {
        if settings == nil {
            settings = RecognitionSettings(modelDirectory: modelDirectory, mode: mode,
                                           useITN: preferences.bool(forKey: Self.senseVoiceITNKey),
                                           recognizeLocal: { [weak self] samples in
                guard let self else { throw CancellationError() }
                return try await self.localRecognition(samples)
            }, onSave: {
                [weak self] source, profile, recognizer, select in
                guard let self else { return }
                guard self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                try profile.save(source)
                if select || source == self.source { self.applySource(source, cloud: recognizer) }
            }, onModeChange: { [weak self] mode in
                self?.mode = mode
                self?.shortcut?.holdCommand = mode == .hold
                self?.shortcut?.interruptCommandGesture()
                self?.preferences.set(mode.rawValue, forKey: "mode")
            }, onITNChange: { [weak self] enabled in
                self?.preferences.set(enabled, forKey: Self.senseVoiceITNKey)
            }, onModelDirectoryChange: { [weak self] directory in
                guard let self, self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再更改模型目录。")
                }
                self.modelDirectory = directory
                self.preferences.set(directory == Configuration.modelDirectory ? nil : directory.path,
                                     forKey: Self.modelDirectoryKey)
                self.localModel = SenseVoiceRecognizer(directory: directory)
                if self.source == .local { self.controller?.recognize = self.localRecognition }
            })
        }
        settings?.open(source, selectAfterSave: selectAfterSave)
    }

    private func reportError(_ message: String) {
        log.error("\(message, privacy: .public)")
        statusMenu?.setError(message)
        refreshMenu()
    }

    private func refreshMenu() {
        guard let controller, let shortcut else { return }
        statusMenu?.update(state: controller.state, source: source, hotKey: shortcut.name)
    }

    @objc private func cancelSession() {
        shortcut?.resetCommandGesture()
        controller?.cancel()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller?.state == .writing else { return .terminateNow }
        quitAfterWriting = true
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.cancel()
        shortcut?.invalidate()
    }
}
