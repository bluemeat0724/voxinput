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
    private var configuredCloudSources: [Source] = []
    private var correctionProviders: [CorrectionProvider] = []
    private var correctionProfilesError: String?
    private var dictionaryEntries: [DictionaryEntry] = []
    private var dictionaryError: String?
    private var correctionMemory = ""
    private var memoryError: String?
    private var recordingForRefine: (source: Source, retainsAudio: Bool)?
    private var cloudReady = false
    private var quitAfterWriting = false
    private let inserter = TextInserter()
    private let refineStore = RefineTakeStore()
    private lazy var feedback = FeedbackPresenter(preferences: preferences)
    private var feedbackSession: UInt64 = 0
    private var announceCancel = true
    private var activeRefine: RefineTakeStore.Lease?
    private var secondPress: Task<Void, Never>?
    private var awaitingSecondPress = false

    static func main() {
        let arguments = CommandLine.arguments
        #if VOXINPUT_DEV
        if arguments.dropFirst().first == "--codex-context-probe" {
            CodexContextProbe.run(Array(arguments.dropFirst(2)))
            return
        }
        #endif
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
        let appMenu = NSMenu(title: "VoxInput")
        appMenu.addItem(withTitle: "退出 VoxInput", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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
            reloadCloudProfiles()
            reloadCorrectionProviders()
            reloadDictionary()
            reloadMemory()
            let controller = DictationController(recognize: localRecognition, insert: inserter.insert)
            recordingMode = mode
            let shortcut = try HotKey(changed: { [weak self, weak controller] pressed in
                guard let self, let controller else { return }
                self.handleShortcut(pressed: pressed, controller: controller)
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
                self?.openSettings()
            }, changeShortcut: { [weak self, weak controller, weak shortcut] value in
                guard let self, let shortcut, controller?.state == .idle else {
                    throw AudioInputError("请等当前听写结束后再保存。")
                }
                try shortcut.setShortcut(value, requestPermission: true)
                self.cancelSecondPress()
                self.preferences.set(shortcut.name, forKey: "hotKey")
                self.log.info("Shortcut: \(shortcut.name, privacy: .public).")
                self.refreshMenu()
            }, startRefine: { [weak self] in self?.requestRefine() })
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
                guard let self, let recording = self.recordingForRefine else { return }
                self.recordingForRefine = nil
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
            catch { reportError(error.localizedDescription) }
            if source != .local {
                do {
                    if let profile = try CloudProfile.load(source) {
                        applySource(source, cloud: try profile.recognizer(for: source))
                    } else {
                        reportError("请在设置的「语音识别」中配置\(source.title)。")
                    }
                } catch { reportError(error.localizedDescription) }
            }
            if source == .local { prepareLocalModel() }
            refreshMenu()
            controller.stateChanged = { [weak self, weak shortcut] state in
                if state == .idle, let self {
                    self.recordingForRefine = nil
                    if let lease = self.activeRefine {
                        self.refineStore.release(lease)
                        self.activeRefine = nil
                    }
                }
                self?.log.info("State: \(state.rawValue, privacy: .public)")
                self?.presentControllerState(state)
                self?.refreshMenu()
                if let status = shortcut?.setCancelEnabled(state == .recording || state == .recognizing || state == .refining),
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
            if let self, await localModel.needsPreparation() {
                let session = self.feedbackSession
                let modelTitle = self.localKind.title
                self.feedback.present(.preparingModel(modelTitle: modelTitle), generation: session)
                await localModel.prepare()?.value
                if self.feedbackSession == session, self.controller?.state == .recognizing {
                    self.feedback.present(
                        FeedbackState.recognizingKind(source: .local, localModelTitle: self.localKind.title),
                        generation: session
                    )
                }
            } else {
                await localModel.prepare()?.value
            }
            return try await localModel.recognize(samples, useITN: preferences.bool(forKey: Self.senseVoiceITNKey))
        }
    }

    private func applySource(_ source: Source, cloud: (([Float]) async throws -> String)? = nil) {
        if source != self.source {
            cancelSecondPress()
            recordingForRefine = nil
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
            correctionProfilesError = error.localizedDescription
        }
    }

    private func reloadDictionary() {
        do {
            dictionaryEntries = try DictionaryEntry.load()
            dictionaryError = nil
        } catch {
            dictionaryEntries = []
            dictionaryError = error.localizedDescription
        }
    }

    private func reloadMemory() {
        do {
            correctionMemory = try CorrectionMemory.load()
            memoryError = nil
        } catch {
            correctionMemory = ""
            memoryError = error.localizedDescription
        }
    }

    private func openSettings(_ source: Source? = nil, selectAfterSave: Bool = false) {
        cancelSecondPress()
        reloadCloudProfiles()
        reloadCorrectionProviders()
        reloadDictionary()
        reloadMemory()
        if settings == nil {
            settings = RecognitionSettings(model: localKind, preferences: preferences, mode: mode,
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
                self.reloadCloudProfiles()
                if select || source == self.source { self.applySource(source, cloud: recognizer) }
                else { self.refreshMenu() }
            }, onEditShortcut: { [weak self] in
                self?.statusMenu?.editShortcut()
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
        settings?.open(source ?? self.source, showRecognition: source != nil, selectAfterSave: selectAfterSave)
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
        case .idle, .recording, .refining:
            break
        case .recognizing:
            feedback.present(FeedbackState.recognizingKind(source: source, localModelTitle: localKind.title),
                             generation: feedbackSession, glow: .recordingStopped)
        case .writing:
            feedback.present(.writing(.submittingPaste), generation: feedbackSession)
        }
    }

    private func reportError(_ message: String, refining: Bool = false) {
        let refining = refining || controller?.state == .refining
        if refining { log.error("Enhancement failed.") }
        else { log.error("\(message, privacy: .private)") }
        statusMenu?.setError(message, title: refining ? "增强失败" : "上次听写失败")
        let title: String
        if refining {
            title = "增强失败"
        } else if message.contains("麦克风") {
            title = "需要麦克风权限"
        } else if message.contains("辅助功能") {
            title = "需要辅助功能权限"
        } else if message.contains("未识别到语音") {
            title = "未识别到语音"
        } else {
            title = "识别失败"
        }
        feedback.present(.notice(title: title, detail: nil, blocking: false))
        refreshMenu()
    }

    private func refreshMenu() {
        guard let controller, let shortcut else { return }
        statusMenu?.update(state: controller.state, source: source, localModel: localKind,
                           hotKey: shortcut.name, canRefine: canRefine, feedback: feedback.current)
        settings?.update(source: source, shortcut: shortcut.name, enhancement: enhancement,
                         cloudSources: configuredCloudSources, correctionProviders: correctionProviders,
                         correctionProfilesError: correctionProfilesError, dictionaryEntries: dictionaryEntries,
                         dictionaryError: dictionaryError, memory: correctionMemory, memoryError: memoryError,
                         editable: controller.state == .idle)
    }

    private var canRefine: Bool {
        guard controller?.state == .idle, let take = refineStore.current() else { return false }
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
            refinable: canRefine,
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
            awaitingSecondPress = true
            secondPress = Task { [weak self, weak controller] in
                do { try await Task.sleep(for: RefineGesture.window) } catch { return }
                guard let self, let controller, self.awaitingSecondPress, controller.state == .idle else { return }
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
            reportError("请在系统设置中允许 VoxInput 访问麦克风。")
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
            recordingForRefine = (source, source == .local && enhancement.cloudASREnabled)
            inserter.prepareFocusedApplication()
            feedback.present(.recording, generation: feedbackSession, glow: .recordingStarted)
        }
    }

    private func requestRefine() {
        cancelSecondPress()
        guard let controller, controller.state == .idle else { return }
        if statusMenu?.editingShortcut == true || settings?.isEditing == true { return }
        guard let (take, lease) = refineStore.begin() else {
            reportError("没有可增强的听写结果，或保留时间已过。", refining: true)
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
                self.feedback.present(.refining(serviceTitle: service.title), generation: session)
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
                self.reportError(result.failures.joined(separator: "\n"), refining: true)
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
                issues.append(reason.message)
                write = write ?? "degraded reason=\(reason.logCode)"
            case .discarded:
                if Task.isCancelled, self.announceCancel {
                    self.feedback.present(.cancelled, generation: session)
                }
                return
            }
            if outcome != .unchanged { self.statusMenu?.setLastTranscript(text) }
            self.statusMenu?.enhancementIssue = issues.isEmpty ? nil : issues.joined(separator: "\n")
            self.statusMenu?.setNotice(FeedbackState.title(for: kind))
            self.feedback.present(kind, generation: session, glow: outcome == .replaced ? .completed : nil)
            self.log.info("Enhancement: write=\(write ?? "unchanged", privacy: .public) failedStages=\(result.failures.count, privacy: .public)")
        }
        if task == nil {
            refineStore.release(lease)
            activeRefine = nil
        }
    }

    private func cancelSecondPress() {
        awaitingSecondPress = false
        secondPress?.cancel()
        secondPress = nil
    }

    @objc private func cancelSession() {
        announceCancel = false
        cancelSecondPress()
        shortcut?.resetCommandGesture()
        recordingForRefine = nil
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
