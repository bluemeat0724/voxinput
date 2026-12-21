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
    typealias Source = Configuration.Source
    private let preferences = UserDefaults.standard
    private var localKind = LocalModel.preferred
    private var modelDirectory: URL { localKind.directory(in: preferences) }
    private var onnxDirectory: URL { LocalModel.senseVoice.directory(in: preferences) }
    private var localAvailable: Bool {
        localKind.isInstalled(in: modelDirectory)
            || (localKind == .senseVoiceCoreML && LocalModel.senseVoice.isInstalled(in: onnxDirectory))
    }
    private lazy var localModel = LocalRecognizer(kind: localKind, directory: modelDirectory, fallbackDirectory: onnxDirectory)
    private static let localModelKey = "localModel"
    private static let senseVoiceITNKey = "senseVoiceUseITN"
    private static let coreMLDefaultsKey = "didSetCoreMLDefaults"
    private var settings: RecognitionSettings?
    private var source = Source.local
    private var mode = Configuration.Mode.toggle
    private var recordingMode = Configuration.Mode.toggle
    private var enhancement = EnhancementSettings()
    private var rewrite = RewriteSettings()
    private var rewriteTemplates: [RewriteTemplate] = RewriteTemplate.defaults
    private var rewriteTemplatesError: InterfaceText?
    private var rewriteShortcutError: InterfaceText?
    private var configuredCloudSources: [Source] = []
    private var correctionProviders: [CorrectionProvider] = []
    private var correctionProfilesError: InterfaceText?
    private var dictionaryEntries: [DictionaryEntry] = []
    private var dictionaryError: InterfaceText?
    private var correctionMemory = ""
    private var memoryError: InterfaceText?
    private var recording: (source: Source, retainsAudio: Bool, target: InsertionTarget?)?
    private var cloudReady = false
    private var quitAfterWriting = false
    private let inserter = TextInserter()
    private let refineStore = RefineTakeStore()
    private lazy var feedback = FeedbackPresenter(preferences: preferences)
    private var feedbackSession: UInt64 = 0
    private var announceCancel = true
    private var silentCancelSession: UInt64?
    private var activeRefine: RefineTakeStore.Lease?
    private var secondPress: Task<Void, Never>?
    private var secondPressGeneration: UInt64 = 0
    private var awaitingSecondPress = false

    static func main() {
        let arguments = CommandLine.arguments
        #if VOXINPUT_DEV
        if arguments.dropFirst().first == "--codex-context-probe" {
            CodexContextProbe.run(Array(arguments.dropFirst(2)))
            return
        }
        #endif
        if arguments.count == 2, arguments[1] == "--settings-ui-check" {
            do {
                // Keep the AppKit window fixtures on the main thread.
                try runSettingsUICheck()
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        if arguments.count > 1 {
            Task {
                do {
                    let isSelfCheck = ["--self-check", "--dictionary-ui-check", "--property-check", "--benchmark"].contains(arguments[1])
                    try await InterfaceLanguage.$override.withValue(isSelfCheck ? .simplifiedChinese : nil) {
                        try await runCommand(arguments)
                    }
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
        let appMenu = NSMenu(title: "VoxInput")
        appMenu.addItem(withTitle: localized("退出 VoxInput"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: localized("编辑"))
        editMenu.addItem(withTitle: localized("剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: localized("复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: localized("粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: localized("全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        return menu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            source = Source(rawValue: preferences.string(forKey: "source") ?? "") ?? .local
            mode = Configuration.Mode(rawValue: preferences.string(forKey: "mode") ?? "") ?? .toggle
            preferences.register(defaults: [
                Self.senseVoiceITNKey: true,
                ScreenGlow.enabledKey: true,
                AppUpdateClient.includePrereleasesKey: true,
            ])
            if LocalModel.preferred == .senseVoiceCoreML, !preferences.bool(forKey: Self.coreMLDefaultsKey) {
                preferences.set(LocalModel.preferred.rawValue, forKey: Self.localModelKey)
                preferences.set(true, forKey: Self.senseVoiceITNKey)
                preferences.set(true, forKey: Self.coreMLDefaultsKey)
            }
            if let selection = LocalModel(rawValue: preferences.string(forKey: Self.localModelKey) ?? ""),
               LocalModel.supported.contains(selection) {
                localKind = selection
            }
            enhancement = EnhancementSettings.load(from: preferences)
            rewrite = RewriteSettings.load(from: preferences)
            reloadCloudProfiles()
            reloadCorrectionProviders()
            reloadDictionary()
            reloadMemory()
            reloadRewriteTemplates()
            let controller = DictationController(recognize: localRecognition) { [weak self] text in
                guard let self, let recording = self.recording else { throw CancellationError() }
                return try await self.inserter.insert(text, into: recording.target)
            }
            controller.formatTranscript = { [preferences] in
                TrailingPeriod.load(from: preferences).apply(to: $0)
            }
            recordingMode = mode
            let shortcut = try HotKey(changed: { [weak self, weak controller] pressed in
                guard let self, let controller else { return }
                self.handleShortcut(pressed: pressed, controller: controller)
            }, cancel: { [weak controller] in controller?.cancel() },
               interruptRecording: { [weak controller] in controller?.cancel(recordingOnly: true) },
               rewriteTriggered: { [weak self] in self?.requestRewrite() })
            shortcut.holdCommand = mode == .hold
            shortcut.commandAllowed = { [weak self, weak controller] in
                guard let self, let controller else { return false }
                return self.statusMenu?.editingShortcut != true && self.settings?.isEditing != true
                    && (controller.state == .idle || controller.state == .recording)
            }
            shortcut.rewriteAllowed = { [weak self, weak controller] in
                guard let self, let controller else { return false }
                return self.rewrite.enabled && self.statusMenu?.editingShortcut != true
                    && self.settings?.isEditing != true && controller.state == .idle
            }
            self.controller = controller
            self.shortcut = shortcut
            let statusMenu = StatusMenu(selectSource: { [weak self] source in
                try self?.selectSource(source)
            }, editRecognition: { [weak self] in
                self?.openSettings()
            }, openRewrite: { [weak self] in
                self?.openSettings(showRewrite: true)
            }, changeShortcut: { [weak self, weak controller, weak shortcut] value in
                guard let self, let shortcut, controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                try shortcut.setShortcut(value, requestPermission: true)
                self.cancelSecondPress()
                self.preferences.set(shortcut.name, forKey: "hotKey")
                self.log.info("Shortcut: \(shortcut.name, privacy: .public).")
                if self.rewrite.enabled && self.rewriteShortcutError != nil {
                    self.applyRewriteShortcut(requestPermission: false)
                }
                self.refreshMenu()
            }, changeRewriteShortcut: { [weak self, weak controller, weak shortcut] value in
                guard let self, let shortcut, controller?.state == .idle else {
                    throw AudioInputError("请等当前操作结束后再保存。")
                }
                if self.rewrite.enabled {
                    try shortcut.setRewriteShortcut(value, requestPermission: true)
                } else if HotKey.canonicalName(value) == shortcut.name {
                    throw AudioInputError("该快捷键已被听写占用。请换一组快捷键。")
                }
                let canonical = HotKey.canonicalName(value) ?? value
                self.rewrite.shortcut = canonical
                self.rewrite.save(in: self.preferences)
                self.rewriteShortcutError = nil
                self.log.info("Rewrite shortcut: \(canonical, privacy: .public).")
                self.refreshMenu()
            }, selectRewriteTemplate: { [weak self] id in
                guard let self, self.controller?.state == .idle else { return }
                self.rewrite.selectedTemplateID = id
                self.rewrite.save(in: self.preferences)
                self.refreshMenu()
            }, startRefine: { [weak self] in self?.requestRefine() },
               clearTranscript: { [weak self] in
                self?.cancelSecondPress()
                self?.refineStore.clear()
                self?.feedback.hide()
            })
            self.statusMenu = statusMenu
            feedback.onChange = { [weak self] _ in self?.refreshMenu() }
            feedback.onElapsedTick = { [weak self] snapshot in self?.statusMenu?.updateElapsed(feedback: snapshot) }
            refineStore.onAvailabilityChange = { [weak self] in self?.refreshMenu() }
            controller.transcriptChanged = { [weak statusMenu] text in
                statusMenu?.setNotice(nil)
                statusMenu?.setLastTranscript(text)
            }
            controller.onCancelled = { [weak self] in
                guard let self, self.announceCancel else { return }
                self.feedback.present(.cancelled, generation: self.feedbackSession)
            }
            controller.completed = { [weak self] samples, text, outcome in
                guard let self, let recording = self.recording else { return }
                self.recording = nil
                switch outcome {
                case .confirmed:
                    self.feedback.present(.pasted, generation: self.feedbackSession, glow: .completed)
                case .copiedToClipboard:
                    self.feedback.present(.copiedToClipboard, generation: self.feedbackSession)
                case .submitted, .unverified:
                    self.feedback.present(.pasteSubmitted, generation: self.feedbackSession)
                }
                self.refineStore.record(source: recording.source, samples: recording.retainsAudio ? samples : nil,
                                        transcript: text, insertion: outcome)
                self.log.info("Insert: outcome=\(Self.insertLog(outcome), privacy: .public)")
            }
            do { try shortcut.setShortcut(preferences.string(forKey: "hotKey") ?? Configuration.defaultHotKey) }
            catch { reportError(error) }
            applyRewriteShortcut(requestPermission: false)
            if source != .local {
                do {
                    if let profile = try CloudProfile.load(source) {
                        applySource(source, cloud: try profile.recognizer(for: source))
                    } else {
                        reportError(AudioInputError("请在设置的「模型服务」中配置\(source.titleText)。"))
                    }
                } catch { reportError(error) }
            }
            if source == .local { prepareLocalModel() }
            refreshMenu()
            controller.stateChanged = { [weak self, weak shortcut] state in
                if state == .idle, let self {
                    self.recording = nil
                    if let lease = self.activeRefine {
                        self.refineStore.release(lease)
                        self.activeRefine = nil
                    }
                }
                self?.log.info("State: \(state.rawValue, privacy: .public)")
                self?.presentControllerState(state)
                self?.refreshMenu()
                if let status = shortcut?.setCancelEnabled(state == .recording || state == .recognizing || state == .refining || state == .rewriting),
                   status != noErr {
                    self?.log.error("Could not register Esc (\(status)).")
                }
                if state == .idle, let self, self.quitAfterWriting {
                    self.quitAfterWriting = false
                    NSApp.terminate(nil)
                }
            }
            controller.reportError = { [weak self] message in
                guard let self, self.silentCancelSession != self.feedbackSession else { return }
                self.reportError(message)
            }
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) {
                log.error("Grant VoxInput Accessibility access to paste into other apps.")
                feedback.present(
                    .notice(
                        title: "需要辅助功能权限",
                        detail: "请在系统设置中允许 VoxInput 使用辅助功能，以便把识别结果写入其他应用。",
                        blocking: true
                    )
                )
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
            log.error("\(error.localizedDescription, privacy: .private)")
            NSApplication.shared.terminate(nil)
        }
    }

    private func selectSource(_ source: Source) throws {
        guard controller?.state == .idle else { return }
        if source == .local {
            applySource(.local)
            if !localAvailable { openSettings(.local) }
        } else if source != self.source || !cloudReady {
            guard let profile = try CloudProfile.load(source) else {
                openSettings(source, selectAfterSave: true)
                return
            }
            applySource(source, cloud: try profile.recognizer(for: source))
        }
    }

    private var localRecognition: ([Float]) async throws -> String {
        { [weak self, localModel, preferences] samples in
            guard let self else { throw CancellationError() }
            let session = self.feedbackSession
            if await localModel.needsPreparation() {
                if await localModel.hasONNXFallback {
                    _ = await localModel.prepare()
                } else {
                    try Task.checkCancellation()
                    let modelTitle = self.localKind.title
                    self.feedback.present(.preparingModel(modelTitle: modelTitle), generation: session)
                    let slowHint = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        guard let self, !Task.isCancelled,
                              self.feedbackSession == session, self.controller?.state == .recognizing else { return }
                        self.feedback.present(.preparingModel(modelTitle: modelTitle, slow: true), generation: session)
                    }
                    defer { slowHint.cancel() }
                    try await localModel.waitForPreparation()
                    slowHint.cancel()
                    if self.feedbackSession == session, self.controller?.state == .recognizing {
                        self.feedback.present(
                            FeedbackState.recognizingKind(source: .local, localModelTitle: self.localKind.title),
                            generation: session
                        )
                    }
                }
            }
            return try await localModel.recognize(samples, useITN: preferences.bool(forKey: Self.senseVoiceITNKey))
        }
    }

    private func applySource(_ source: Source, cloud: (([Float]) async throws -> String)? = nil) {
        if source != self.source {
            cancelSecondPress()
            recording = nil
            refineStore.clear()
        }
        controller?.recognize = cloud ?? localRecognition
        cloudReady = cloud != nil
        self.source = source
        preferences.set(source.rawValue, forKey: "source")
        statusMenu?.setError(nil)
        if source == .local { prepareLocalModel() }
        log.info("Recognition source: \(source.rawValue, privacy: .public).")
        refreshMenu()
    }

    private func prepareLocalModel() {
        guard localKind == .senseVoiceCoreML else { return }
        Task { [localModel] in await localModel.prepare() }
    }

    private func reloadCloudProfiles() {
        configuredCloudSources = Source.allCases.filter {
            $0 != .local && (try? SupplementRecognition.loadRecognizer($0)) != nil
        }
    }

    private func reloadCorrectionProviders() {
        do {
            correctionProviders = try CorrectionProvider.load()
            correctionProfilesError = nil
        } catch {
            correctionProviders = []
            correctionProfilesError = InterfaceText(error: error)
        }
    }

    private func reloadDictionary() {
        do {
            dictionaryEntries = try DictionaryEntry.load()
            dictionaryError = nil
        } catch {
            dictionaryEntries = []
            dictionaryError = InterfaceText(error: error)
        }
    }

    private func reloadMemory() {
        do {
            correctionMemory = try CorrectionMemory.load()
            memoryError = nil
        } catch {
            correctionMemory = ""
            memoryError = InterfaceText(error: error)
        }
    }

    private func reloadRewriteTemplates() {
        do {
            rewriteTemplates = try RewriteTemplate.load()
            rewriteTemplatesError = nil
        } catch {
            rewriteTemplates = []
            rewriteTemplatesError = InterfaceText(error: error)
        }
    }

    private func applyRewriteShortcut(requestPermission: Bool) {
        guard let shortcut else { return }
        guard rewrite.enabled else {
            try? shortcut.setRewriteShortcut(nil)
            rewriteShortcutError = nil
            return
        }
        do {
            try shortcut.setRewriteShortcut(rewrite.shortcut, requestPermission: requestPermission)
            rewriteShortcutError = nil
        } catch {
            try? shortcut.setRewriteShortcut(nil)
            rewriteShortcutError = InterfaceText(error: error)
            log.notice("Rewrite shortcut unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func openSettings(_ source: Source? = nil, showRewrite: Bool = false, selectAfterSave: Bool = false) {
        cancelSecondPress()
        reloadCloudProfiles()
        reloadCorrectionProviders()
        reloadDictionary()
        reloadMemory()
        reloadRewriteTemplates()
        if settings == nil {
            settings = RecognitionSettings(model: localKind, preferences: preferences, mode: mode,
                                           useITN: preferences.bool(forKey: Self.senseVoiceITNKey),
                                           recognizeLocal: { [weak self] samples in
                guard let self, self.controller?.state == .idle else { throw CancellationError() }
                let model = self.localModel
                try await model.waitForPreparation()
                return try await model.recognize(samples, useITN: self.preferences.bool(forKey: Self.senseVoiceITNKey))
            }, onSelectSource: { [weak self] source in
                try self?.selectSource(source)
            }, onSave: {
                [weak self] source, profile, recognizer, select in
                guard let self else { return }
                guard self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                try profile.save(source)
                self.reloadCloudProfiles()
                if select || source == self.source { self.applySource(source, cloud: recognizer) }
                else { self.refreshMenu() }
            }, onEditShortcut: { [weak self] in
                self?.statusMenu?.editShortcut()
            }, onLanguageChange: { [weak self] in
                NSApp.mainMenu = Self.makeMainMenu()
                InterfaceCopy.refresh()
                self?.settings?.refreshLanguage()
                self?.feedback.refreshLanguage()
                self?.refreshMenu()
            }, onModeChange: { [weak self] mode in
                self?.cancelSecondPress()
                self?.mode = mode
                self?.shortcut?.holdCommand = mode == .hold
                self?.shortcut?.interruptCommandGesture()
                self?.preferences.set(mode.rawValue, forKey: "mode")
            }, onITNChange: { [weak self] enabled in
                self?.preferences.set(enabled, forKey: Self.senseVoiceITNKey)
            }, onLocalModelChange: { [weak self] model, directory in
                guard let self, self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再更改本地模型。")
                }
                self.localKind = model
                self.preferences.set(model.rawValue, forKey: Self.localModelKey)
                self.preferences.set(directory == model.defaultDirectory ? nil : directory.path, forKey: model.directoryKey)
                self.localModel = LocalRecognizer(kind: model, directory: directory, fallbackDirectory: self.onnxDirectory)
                if self.source == .local {
                    self.controller?.recognize = self.localRecognition
                    self.prepareLocalModel()
                }
                self.refreshMenu()
            }, onModelInstalled: { [weak self] in
                self?.prepareLocalModel()
            }, onEnhancementChange: { [weak self] enhancement in
                guard let self, self.controller?.state == .idle else { return }
                self.cancelSecondPress()
                let disabling = self.enhancement.cloudASREnabled && !enhancement.cloudASREnabled
                self.enhancement = enhancement
                enhancement.save(in: self.preferences)
                if disabling { self.refineStore.discardAudio() }
                self.refreshMenu()
            }, onRewriteChange: { [weak self] next in
                guard let self, self.controller?.state == .idle else { return }
                let toggledOn = !self.rewrite.enabled && next.enabled
                let shortcutChanged = self.rewrite.shortcut != next.shortcut
                self.rewrite = next
                next.save(in: self.preferences)
                if toggledOn || shortcutChanged || !next.enabled {
                    self.applyRewriteShortcut(requestPermission: toggledOn)
                }
                self.refreshMenu()
            }, onEditRewriteShortcut: { [weak self] in
                self?.statusMenu?.editRewriteShortcut()
            }, onSaveRewriteTemplates: { [weak self] templates in
                guard let self, self.controller?.state == .idle else {
                    throw AudioInputError("请等当前操作结束后再保存。")
                }
                if let error = self.rewriteTemplatesError { throw AudioInputError(error) }
                let saved = try RewriteTemplate.save(templates)
                self.rewriteTemplates = saved
                if !saved.contains(where: { $0.id == self.rewrite.selectedTemplateID }),
                   let first = saved.first {
                    self.rewrite.selectedTemplateID = first.id
                    self.rewrite.save(in: self.preferences)
                }
                self.refreshMenu()
                return saved
            }, onSaveCorrectionProviders: { [weak self] providers in
                guard let self, self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                if let error = self.correctionProfilesError { throw AudioInputError(error) }
                self.correctionProviders = try CorrectionProvider.save(providers)
                if let selected = self.enhancement.correctionProviderID,
                   !self.correctionProviders.contains(where: { $0.id == selected }) {
                    self.enhancement.correctionProviderID = nil
                    self.enhancement.save(in: self.preferences)
                }
                // Keep a removed rewrite ID. Only an explicit nil opts into the correction provider.
                self.cancelSecondPress()
                self.refreshMenu()
            }, onSaveDictionary: { [weak self] entries in
                guard let self, self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                if let error = self.dictionaryError { throw AudioInputError(error) }
                let saved = try DictionaryEntry.save(entries)
                self.dictionaryEntries = saved
                self.cancelSecondPress()
                self.refreshMenu()
                return saved
            }, onSaveMemory: { [weak self] content in
                guard let self, self.controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                if let error = self.memoryError { throw AudioInputError(error) }
                let saved = try CorrectionMemory.save(content)
                self.correctionMemory = saved
                self.cancelSecondPress()
                self.refreshMenu()
                return saved
            }, onPrepareTerminateForUpdate: { [weak self] in
                guard let self, self.controller?.state == .idle else { return false }
                self.cancelSecondPress()
                return true
            })
        }
        refreshMenu()
        let destination: RecognitionSettings.Destination = if let source {
            .asr(source, selectAfterSave: selectAfterSave)
        } else if showRewrite {
            .rewrite
        } else {
            .current
        }
        settings?.open(self.source, destination: destination)
    }

    private static func insertLog(_ outcome: InsertionOutcome) -> String {
        switch outcome {
        case .confirmed: "pasted"
        case .copiedToClipboard: "copied"
        case .submitted(let reason): "submitted reason=\(reason.rawValue)"
        case .unverified(let reason): "unverified reason=\(reason.rawValue)"
        }
    }

    private func presentControllerState(_ state: DictationController.State) {
        switch state {
        case .idle:
            if feedback.current.kind.isInProgress { feedback.hide() }
        case .recording, .refining, .rewriting:
            break
        case .recognizing:
            feedback.present(FeedbackState.recognizingKind(source: source, localModelTitle: localKind.title),
                             generation: feedbackSession, glow: .recordingStopped)
        case .writing:
            feedback.present(.writing(.submittingPaste), generation: feedbackSession)
        }
    }

    private func reportError(_ error: any Error, refining: Bool = false, rewriting: Bool = false) {
        let rewriting = rewriting || controller?.state == .rewriting
        let refining = !rewriting && (refining || controller?.state == .refining)
        if rewriting { log.error("Rewrite failed.") }
        else if refining { log.error("Enhancement failed.") }
        else { log.error("\(error.localizedDescription, privacy: .private)") }
        let menuTitle: InterfaceText = rewriting ? "改写失败" : (refining ? "增强失败" : "上次听写失败")
        statusMenu?.setError(InterfaceText(error: error), title: menuTitle)
        let reason = (error as? AudioInputError)?.reason ?? .failure
        let title = rewriting || refining ? menuTitle : FeedbackState.errorTitle(for: reason)
        feedback.present(.notice(title: title, detail: nil, blocking: false))
        refreshMenu()
    }

    private func refreshMenu() {
        guard let controller, let shortcut else { return }
        statusMenu?.update(
            state: controller.state, source: source, localModel: localKind,
            hotKey: shortcut.name, canRefine: canRefine(),
            rewriteEnabled: rewrite.enabled,
            rewriteHotKey: rewrite.shortcut,
            rewriteTemplates: rewriteTemplates,
            activeRewriteTemplate: rewrite.resolvedTemplate(in: rewriteTemplates),
            feedback: feedback.current
        )
        settings?.update(
            source: source, shortcut: shortcut.name, enhancement: enhancement,
            rewrite: rewrite, rewriteTemplates: rewriteTemplates,
            rewriteTemplatesError: rewriteTemplatesError, rewriteShortcutError: rewriteShortcutError,
            cloudSources: configuredCloudSources, correctionProviders: correctionProviders,
            correctionProfilesError: correctionProfilesError, dictionaryEntries: dictionaryEntries,
            dictionaryError: dictionaryError, memory: correctionMemory, memoryError: memoryError,
            editable: controller.state == .idle
        )
    }

    private func canRefine(forShortcut: Bool = false) -> Bool {
        guard controller?.state == .idle, let take = refineStore.current(forShortcut: forShortcut) else { return false }
        return rerecognitionSource(for: take) != nil || selectedCorrection != nil
    }

    private func rerecognitionSource(for take: RefineTakeStore.Take) -> Source? {
        guard take.source == .local, take.samples != nil, enhancement.cloudASREnabled,
              let service = enhancement.cloudASRSource, configuredCloudSources.contains(service) else { return nil }
        return service
    }

    private var selectedCorrection: CorrectionProvider? {
        guard enhancement.correctionEnabled, let id = enhancement.correctionProviderID else { return nil }
        return correctionProviders.first { $0.id == id }
    }

    private func handleShortcut(pressed: Bool, controller: DictationController) {
        if pressed, controller.state == .idle,
           statusMenu?.editingShortcut == true || settings?.isEditing == true {
            cancelSecondPress()
            if statusMenu?.editingShortcut == true { statusMenu?.previewActiveShortcut() }
            return
        }
        let decision = RefineGesture.decision(
            mode: controller.state == .recording ? recordingMode : mode,
            state: controller.state,
            refinable: canRefine(forShortcut: true),
            pressed: pressed,
            awaitingSecondPress: awaitingSecondPress
        )
        switch decision {
        case .ignore:
            return
        case .stopRecording:
            cancelSecondPress()
            controller.stop()
        case .waitForSecondPress:
            secondPressGeneration &+= 1
            let generation = secondPressGeneration
            awaitingSecondPress = true
            secondPress = Task { [weak self, weak controller] in
                do { try await Task.sleep(for: RefineGesture.window) } catch { return }
                guard let self, let controller, !Task.isCancelled,
                      self.secondPressGeneration == generation,
                      self.awaitingSecondPress, controller.state == .idle else { return }
                self.cancelSecondPress()
                self.startRecording(controller: controller)
            }
        case .refine:
            cancelSecondPress()
            requestRefine()
        case .startRecording:
            cancelSecondPress()
            startRecording(controller: controller)
        }
    }

    private func startRecording(controller: DictationController) {
        if statusMenu?.editingShortcut == true {
            statusMenu?.previewActiveShortcut()
            return
        }
        guard settings?.isEditing != true else { return }
        if source == .local && !localAvailable {
            openSettings(.local)
            return
        }
        if source != .local && !cloudReady {
            openSettings(source, selectAfterSave: true)
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            reportError(AudioInputError("请在系统设置中允许 VoxInput 访问麦克风。", reason: .microphone))
            return
        }
        recordingMode = mode
        statusMenu?.setError(nil)
        statusMenu?.setNotice(nil)
        statusMenu?.enhancementIssue = nil
        feedbackSession = feedback.beginSession()
        controller.start()
        if controller.state == .recording {
            refineStore.clear()
            recording = (source, source == .local && enhancement.cloudASREnabled, try? inserter.prepareFocusedApplication())
            feedback.present(.recording, generation: feedbackSession, glow: .recordingStarted)
        }
    }

    private func requestRefine() {
        cancelSecondPress()
        guard let controller, controller.state == .idle else { return }
        if statusMenu?.editingShortcut == true || settings?.isEditing == true { return }
        guard let (take, lease) = refineStore.begin() else {
            reportError(AudioInputError("没有可增强的听写结果，或保留时间已过。"), refining: true)
            return
        }
        let service = rerecognitionSource(for: take)
        let correction = selectedCorrection
        let dictionary = enhancement.usesDictionary ? dictionaryEntries : []
        let memory = enhancement.usesMemory && CorrectionMemory.hasContent(correctionMemory) ? correctionMemory : nil
        guard service != nil || correction != nil else {
            refineStore.release(lease)
            return
        }
        statusMenu?.setError(nil)
        statusMenu?.setNotice(nil)
        statusMenu?.enhancementIssue = nil
        feedbackSession = feedback.beginSession()
        activeRefine = lease
        let session = feedbackSession
        let asr: (@MainActor () async throws -> String)?
        if let service, let samples = take.samples {
            asr = { [weak self] in
                guard let self, self.refineStore.isValid(lease) else { throw CancellationError() }
                self.feedback.present(.refining(serviceTitle: service.titleText), generation: session)
                let recognize: ([Float]) async throws -> String
                do { recognize = try SupplementRecognition.loadRecognizer(service) }
                catch {
                    self.configuredCloudSources.removeAll { $0 == service }
                    throw error
                }
                return try await recognize(samples)
            }
        } else { asr = nil }
        let correct: (@MainActor (String) async throws -> String)?
        if let correction {
            correct = { [weak self] text in
                guard let self, self.refineStore.isValid(lease) else { throw CancellationError() }
                self.feedback.present(.correcting(modelTitle: try correction.preset.name), generation: session)
                return try await CorrectionClient(provider: correction)
                    .correct(text, dictionary: dictionary, memory: memory)
            }
        } else { correct = nil }

        let task = controller.refine(run: {
            try await SupplementRecognition.enhance(take.transcript, rerecognize: asr, correct: correct)
        }) { [weak self] result in
            guard let self, self.refineStore.isValid(lease) else { return }
            guard let text = result.text else {
                self.reportError(AudioInputError(.lines(result.failures)), refining: true)
                return
            }
            var write: String?
            let outcome = await SupplementRecognition.apply(
                text, lease: lease, take: take, store: self.refineStore
            ) { credential, value in
                self.feedback.present(.writing(.confirmingReplace), generation: session)
                let replacement = await self.inserter.replace(credential, with: value, isCancelled: {
                    Task.isCancelled || !self.refineStore.isValid(lease)
                }, onWriteIssued: {
                    self.refineStore.consume(lease)
                })
                write = replacement.logCode
                return replacement.outcome
            }
            guard self.refineStore.isValid(lease) else { return }
            let kind: FeedbackKind
            var issues = result.failures
            switch outcome {
            case .unchanged: kind = .supplementUnchanged
            case .replaced: kind = .supplementReplaced
            case .submitted: kind = .supplementSubmitted
            case .degraded(let reason):
                kind = .supplementSkipped(reason)
                issues.append(reason.messageText)
                write = write ?? "degraded reason=\(reason.logCode)"
            case .discarded:
                if Task.isCancelled, self.announceCancel, self.silentCancelSession != session {
                    self.feedback.present(.cancelled, generation: session)
                }
                return
            }
            if outcome != .unchanged { self.statusMenu?.setLastTranscript(text) }
            self.statusMenu?.enhancementIssue = issues.isEmpty ? nil : .lines(issues)
            self.statusMenu?.setNotice(FeedbackState.titleText(for: kind))
            self.feedback.present(kind, generation: session, glow: outcome == .replaced ? .completed : nil)
            self.log.info("Enhancement: write=\(write ?? "unchanged", privacy: .public) failedStages=\(result.failures.count, privacy: .public)")
        }
        if task == nil {
            refineStore.release(lease)
            activeRefine = nil
        }
    }

    private func requestRewrite() {
        cancelSecondPress()
        guard rewrite.enabled, let controller, controller.state == .idle else { return }
        if statusMenu?.editingShortcut == true || settings?.isEditing == true { return }
        if let templatesError = rewriteTemplatesError {
            statusMenu?.setError(templatesError, title: "改写失败")
            feedback.present(.notice(title: "改写模板配置无效", detail: nil, blocking: false))
            refreshMenu()
            return
        }
        guard let template = rewrite.resolvedTemplate(in: rewriteTemplates) else {
            statusMenu?.setError("没有可用的改写模板。请在设置的「双击改写」中添加或恢复默认模板。", title: "改写失败")
            feedback.present(.notice(title: "未配置改写模板", detail: nil, blocking: false))
            refreshMenu()
            return
        }
        if let profilesError = correctionProfilesError {
            statusMenu?.setError(profilesError, title: "改写失败")
            feedback.present(.notice(title: "未配置改写模型", detail: nil, blocking: false))
            refreshMenu()
            return
        }
        guard let provider = rewrite.resolvedProvider(in: correctionProviders, fallbackID: enhancement.correctionProviderID) else {
            statusMenu?.setError("请先在设置的「模型服务」中配置大模型服务商，并在「双击改写」或「双击增强」中选择。", title: "改写失败")
            feedback.present(.notice(title: "未配置改写模型", detail: nil, blocking: false))
            refreshMenu()
            return
        }
        statusMenu?.setError(nil)
        statusMenu?.setNotice(nil)
        statusMenu?.enhancementIssue = nil
        feedbackSession = feedback.beginSession()
        let session = feedbackSession

        enum RewriteRunResult {
            case captureFailed(FocusedTextFailure)
            case rewritten(FocusedTextSnapshot, String)
        }

        _ = controller.rewrite(run: { [weak self] () async throws -> RewriteRunResult in
            guard let self else { throw CancellationError() }
            let captured = await self.inserter.captureFocusedText()
            try Task.checkCancellation()
            switch captured {
            case .failure(let failure):
                return .captureFailed(failure)
            case .success(let snapshot):
                self.feedback.present(.rewriting(templateName: template.displayName), generation: session)
                let client = try CorrectionClient(provider: provider)
                let output = try await client.rewrite(snapshot.credential.transcript, templatePrompt: template.prompt)
                return .rewritten(snapshot, output)
            }
        }) { [weak self] result in
            guard let self else { return }
            guard !Task.isCancelled else {
                if self.announceCancel, self.silentCancelSession != session {
                    self.feedback.present(.cancelled, generation: session)
                }
                return
            }
            let snapshot: FocusedTextSnapshot
            let rewritten: String
            switch result {
            case .captureFailed(let failure):
                let blocking = failure == .accessibilityDenied
                self.feedback.present(.notice(title: failure.title, detail: nil, blocking: blocking), generation: session)
                self.log.info("Rewrite skipped: \(failure.title.string, privacy: .public)")
                return
            case .rewritten(let capturedSnapshot, let text):
                snapshot = capturedSnapshot
                rewritten = text
            }
            if rewritten == snapshot.credential.transcript {
                self.statusMenu?.setNotice(FeedbackState.titleText(for: .rewriteUnchanged))
                self.feedback.present(.rewriteUnchanged, generation: session)
                self.log.info("Rewrite: unchanged.")
                return
            }
            self.feedback.present(.writing(.confirmingReplace), generation: session)
            let replacement = await self.inserter.replace(
                snapshot.credential,
                with: rewritten,
                isCancelled: { Task.isCancelled },
                onWriteIssued: {
                    self.refineStore.clear()
                }
            )
            guard self.silentCancelSession != session else { return }
            let kind: FeedbackKind
            var issue: InterfaceText?
            switch replacement.outcome {
            case .replaced, .replacedCursorUncollapsed, .replacedByPaste, .replacedByPasteCursorUncollapsed:
                kind = .supplementReplaced
            case .submitted:
                kind = .supplementSubmitted
            case .failed(let reason):
                if Task.isCancelled {
                    if self.announceCancel, self.silentCancelSession != session {
                        self.feedback.present(.cancelled, generation: session)
                    }
                    return
                }
                kind = .rewriteSkipped(reason)
                issue = reason.messageText
            }
            self.statusMenu?.setLastTranscript(rewritten)
            self.statusMenu?.enhancementIssue = issue
            self.statusMenu?.setNotice(FeedbackState.titleText(for: kind))
            self.feedback.present(kind, generation: session, glow: replacement.didReplace ? .completed : nil)
            self.log.info("Rewrite: selection=\(snapshot.isSelection, privacy: .public) write=\(replacement.logCode, privacy: .public)")
        }
    }

    private func cancelSecondPress() {
        secondPressGeneration &+= 1
        awaitingSecondPress = false
        secondPress?.cancel()
        secondPress = nil
    }

    @objc private func cancelSession() {
        announceCancel = false
        silentCancelSession = feedbackSession
        cancelSecondPress()
        shortcut?.resetCommandGesture()
        recording = nil
        refineStore.clear()
        controller?.cancel()
        feedback.hide()
        announceCancel = true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller?.isWriting == true else { return .terminateNow }
        quitAfterWriting = true
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelSecondPress()
        refineStore.clear()
        controller?.cancel()
        shortcut?.invalidate()
    }
}
