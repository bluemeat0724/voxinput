import AppKit

@MainActor
final class RecognitionSettings: NSWindowController, NSWindowDelegate {
    private typealias Source = Configuration.Source
    private typealias Recognize = ([Float]) async throws -> String

    private let sources = NSSegmentedControl(
        labels: Configuration.Source.allCases.map {
            switch $0 {
            case .local: "本地模型"
            case .plan: "Token Plan"
            case .payAsYouGo: "按量付费"
            case .deepSeek: "DeepSeek"
            }
        }, trackingMode: .selectOne, target: nil, action: nil
    )
    private let mode = NSPopUpButton()
    private let itn = NSButton(checkboxWithTitle: "启用数字格式化和标点（ITN）", target: nil, action: nil)
    private let key = NSSecureTextField()
    private let base = NSTextField()
    private let cloudModel = NSTextField(labelWithString: "模型  \(QwenRecognizer.defaultModel)")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let localTestMessage = NSTextField(wrappingLabelWithString: "")
    private let modelStatus = NSTextField(wrappingLabelWithString: "")
    private let modelPath = NSTextField(labelWithString: "")
    private let chooseDirectory = NSButton(title: "选择目录…", target: nil, action: nil)
    private let resetDirectory = NSButton(title: "恢复默认", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let download = NSButton(title: "下载模型", target: nil, action: nil)
    private let test = NSButton(title: "测试转写", target: nil, action: nil)
    private let localTest = NSButton(title: "测试转写", target: nil, action: nil)
    private let save = NSButton(title: "保存", target: nil, action: nil)
    private let cloud = NSStackView()
    private let local = NSStackView()

    private var modelDirectory: URL
    private let recognizeLocal: Recognize
    private let onSave: (Source, CloudProfile, @escaping Recognize, Bool) throws -> Void
    private let onModeChange: (Configuration.Mode) -> Void
    private let onITNChange: (Bool) -> Void
    private let onModelDirectoryChange: (URL) throws -> Void
    private var source = Source.local
    private var selectOnSave: Source?
    private var testTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var downloadID: UUID?
    private var downloadMessage: String?
    private var downloadedBytes: Int64 = 0
    private var verifyingDownload = false
    private var pasteMonitor: Any?
    var isEditing: Bool { window?.isKeyWindow == true || window?.attachedSheet?.isKeyWindow == true }

    init(modelDirectory: URL, mode initialMode: Configuration.Mode, useITN: Bool,
         recognizeLocal: @escaping ([Float]) async throws -> String,
         onSave: @escaping (Configuration.Source, CloudProfile, @escaping ([Float]) async throws -> String, Bool) throws -> Void,
         onModeChange: @escaping (Configuration.Mode) -> Void,
         onITNChange: @escaping (Bool) -> Void,
         onModelDirectoryChange: @escaping (URL) throws -> Void) {
        self.modelDirectory = modelDirectory
        self.recognizeLocal = recognizeLocal
        self.onSave = onSave
        self.onModeChange = onModeChange
        self.onITNChange = onITNChange
        self.onModelDirectoryChange = onModelDirectoryChange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 502, height: 345),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "服务设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        sources.target = self
        sources.action = #selector(switchSource)
        sources.setAccessibilityLabel("识别来源配置")
        window.initialFirstResponder = sources
        mode.addItems(withTitles: ["按一下开始／结束", "按住说话"])
        mode.selectItem(at: initialMode == .toggle ? 0 : 1)
        mode.target = self
        mode.action = #selector(changeHotKeyMode)
        mode.setAccessibilityLabel("快捷键触发")
        itn.state = useITN ? .on : .off
        itn.target = self
        itn.action = #selector(changeITN)
        itn.setAccessibilityHelp("仅适用于本地 SenseVoice。关闭后，数字可能以汉字输出。")
        key.setAccessibilityLabel("API Key")
        base.setAccessibilityLabel("Base URL")
        for field in [key, base] {
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.isAutomaticTextCompletionEnabled = false
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        cloudModel.textColor = .secondaryLabelColor
        for label in [message, localTestMessage] {
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 3
            label.isSelectable = true
        }
        localTestMessage.isHidden = true
        modelStatus.maximumNumberOfLines = 3
        modelPath.isSelectable = true
        modelPath.usesSingleLineMode = true
        modelPath.lineBreakMode = .byTruncatingMiddle
        chooseDirectory.setAccessibilityLabel("选择模型目录")
        resetDirectory.setAccessibilityLabel("恢复默认模型目录")
        let directoryActions = NSStackView(views: [NSTextField(labelWithString: "模型目录"), chooseDirectory, resetDirectory])
        directoryActions.spacing = 8
        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 1
        progress.setAccessibilityLabel("模型下载进度")
        for (button, action) in [(chooseDirectory, #selector(chooseModelDirectory)),
                                 (resetDirectory, #selector(resetModelDirectory)), (download, #selector(downloadModel)),
                                 (test, #selector(testRecognition)), (localTest, #selector(testRecognition)),
                                 (save, #selector(saveProfile))] {
            button.target = self
            button.action = action
        }
        save.keyEquivalent = "\r"
        let keyLabel = NSTextField(labelWithString: "API Key")
        let baseLabel = NSTextField(labelWithString: "Base URL")
        let form = NSGridView(views: [[keyLabel, key], [baseLabel, base]])
        form.columnSpacing = 12
        form.rowSpacing = 10
        form.column(at: 0).width = max(keyLabel.intrinsicContentSize.width, baseLabel.intrinsicContentSize.width)
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill
        let actions = NSStackView(views: [test, save])
        actions.spacing = 8

        for section in [local, cloud] {
            section.orientation = .vertical
            section.alignment = .leading
            section.spacing = 12
        }
        for view in [form, cloudModel, actions, message] { cloud.addArrangedSubview(view) }
        for view in [directoryActions, modelPath, modelStatus, progress, download, itn, localTest, localTestMessage] {
            local.addArrangedSubview(view)
        }

        let modeRow = NSStackView(views: [NSTextField(labelWithString: "快捷键触发"), mode])
        modeRow.spacing = 10
        let separator = NSBox()
        separator.boxType = .separator
        let content = NSView()
        window.contentView = content
        let body = NSStackView(views: [sources, separator, local, cloud, modeRow])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 15
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            body.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            body.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
            sources.widthAnchor.constraint(equalTo: body.widthAnchor),
            separator.widthAnchor.constraint(equalTo: body.widthAnchor),
            cloud.widthAnchor.constraint(equalTo: body.widthAnchor),
            local.widthAnchor.constraint(equalTo: body.widthAnchor),
            form.widthAnchor.constraint(equalTo: cloud.widthAnchor),
            message.widthAnchor.constraint(equalTo: cloud.widthAnchor),
            localTestMessage.widthAnchor.constraint(equalTo: local.widthAnchor),
            modelStatus.widthAnchor.constraint(equalTo: local.widthAnchor),
            modelPath.widthAnchor.constraint(equalTo: local.widthAnchor),
            progress.widthAnchor.constraint(equalTo: local.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func windowDidBecomeKey(_ notification: Notification) {
        guard pasteMonitor == nil else { return }
        // In a menu-bar app, Command-V does not always reach the Edit menu.
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, (event.window ?? NSApp.keyWindow) === window,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  let editor = window.firstResponder as? NSText,
                  editor === self.key.currentEditor() || editor === self.base.currentEditor() else { return event }
            editor.paste(nil)
            return nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
    }

    func open(_ source: Configuration.Source, selectAfterSave: Bool = false) {
        if window?.isVisible != true || self.source != source || selectAfterSave {
            selectOnSave = selectAfterSave ? source : nil
            sources.selectedSegment = Source.allCases.firstIndex(of: source) ?? 0
            switchSource()
        }
        showWindow(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func switchSource() {
        window?.makeFirstResponder(sources)
        cancelTest()
        source = Source.allCases[sources.selectedSegment]
        local.isHidden = source != .local
        cloud.isHidden = source == .local
        guard source != .local else {
            refreshDownload()
            return
        }
        save.title = selectOnSave == source ? "保存并切换" : "保存"
        key.stringValue = ""
        base.stringValue = source.defaultBaseURL
        base.isEditable = source != .deepSeek
        cloudModel.isHidden = source == .deepSeek
        message.stringValue = source == .deepSeek ? "测试会向 DeepSeek 发送一段示例音频。" : "测试会发送一段示例音频。"
        do {
            if let profile = try CloudProfile.load(source) {
                key.stringValue = profile.key
                if source != .deepSeek { base.stringValue = profile.baseURL }
            }
        } catch {
            message.stringValue = error.localizedDescription
        }
    }

    @objc private func changeHotKeyMode() { onModeChange(mode.indexOfSelectedItem == 0 ? .toggle : .hold) }

    @objc private func changeITN() {
        localTestMessage.isHidden = true
        onITNChange(itn.state == .on)
    }

    @objc private func saveProfile() {
        do {
            window?.makeFirstResponder(nil)
            let (profile, recognizer) = try editedProfile()
            try onSave(source, profile, recognizer, selectOnSave == source)
            if selectOnSave == source { selectOnSave = nil }
            save.title = "保存"
            message.stringValue = "已保存\(source.title)。"
        } catch {
            message.stringValue = error.localizedDescription
        }
    }

    @objc private func testRecognition() {
        guard testTask == nil else { return }
        let testingLocally = source == .local
        if testingLocally {
            guard downloadTask == nil, SenseVoiceModel.isInstalled(in: modelDirectory) else { return }
        }
        let feedback = testingLocally ? localTestMessage : message
        feedback.isHidden = false
        do {
            window?.makeFirstResponder(nil)
            let recognizer = testingLocally ? recognizeLocal : try editedProfile().1
            guard let sample = Bundle.main.url(forResource: "recognition-test", withExtension: "wav") else {
                throw AudioInputError("找不到随应用附带的测试音频。")
            }
            let samples = try SenseVoiceRecognizer.readWAV(sample.path)
            feedback.stringValue = "正在转写示例音频…"
            testTask = Task { [weak self, weak feedback] in
                let started = ProcessInfo.processInfo.systemUptime
                let result: String
                do {
                    let text = try await recognizer(samples)
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw AudioInputError("未识别到语音。")
                    }
                    result = "转写成功：\(text)"
                } catch {
                    result = error.localizedDescription
                }
                guard !Task.isCancelled else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                feedback?.stringValue = "耗时 \(String(format: "%.2f", elapsed)) 秒 · \(result)"
                self?.testTask = nil
                self?.updateTestControls()
            }
            updateTestControls()
        } catch {
            feedback.stringValue = error.localizedDescription
        }
    }

    private func editedProfile() throws -> (CloudProfile, Recognize) {
        let profile = CloudProfile(key: key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                  baseURL: base.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        return (profile, try profile.recognizer(for: source))
    }

    private func updateTestControls() {
        let testing = testTask != nil
        for control in [key, base, test, save] as [NSControl] { control.isEnabled = !testing }
        itn.isEnabled = !testing
        refreshDownload()
    }

    private func cancelTest() {
        testTask?.cancel()
        testTask = nil
        localTestMessage.isHidden = true
        updateTestControls()
    }

    @objc private func chooseModelDirectory() {
        guard downloadTask == nil, testTask == nil, let window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 SenseVoice 模型目录"
        panel.prompt = "选择目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = modelDirectory
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let directory = panel.url {
                self?.changeModelDirectory(to: directory.standardizedFileURL)
            }
        }
    }

    @objc private func resetModelDirectory() { changeModelDirectory(to: Configuration.modelDirectory) }

    private func changeModelDirectory(to directory: URL) {
        guard downloadTask == nil, testTask == nil, directory != modelDirectory else { return }
        do {
            try onModelDirectoryChange(directory)
            modelDirectory = directory
            downloadMessage = nil
            localTestMessage.isHidden = true
            refreshDownload()
        } catch {
            modelStatus.stringValue = error.localizedDescription
        }
    }

    @objc private func downloadModel() {
        guard testTask == nil else { return }
        if let downloadTask {
            guard !verifyingDownload, !downloadTask.isCancelled else { return }
            downloadTask.cancel()
            refreshDownload()
            return
        }
        let id = UUID()
        downloadID = id
        downloadMessage = nil
        verifyingDownload = false
        downloadedBytes = 0
        progress.doubleValue = 0
        downloadTask = Task { [weak self, modelDirectory] in
            let speed = Task { [weak self] in
                var previousBytes: Int64 = 0
                var sampledAt = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    guard let self, self.downloadID == id, self.downloadTask?.isCancelled == false,
                          !self.verifyingDownload else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let bytesPerSecond = Int64(Double(self.downloadedBytes - previousBytes) / (now - sampledAt))
                    sampledAt = now
                    previousBytes = self.downloadedBytes
                    let rate = ByteCountFormatter.string(fromByteCount: bytesPerSecond, countStyle: .decimal)
                    let percent = Int(self.progress.doubleValue * 100)
                    self.modelStatus.stringValue = "正在下载 SenseVoice Small… \(percent)% · \(rate)/s"
                }
            }
            defer { speed.cancel() }
            do {
                try await SenseVoiceModel.download(to: modelDirectory) { [weak self] fraction, bytes in
                    guard let self, self.downloadID == id, self.downloadTask?.isCancelled == false,
                          !self.verifyingDownload else { return }
                    if let fraction {
                        self.downloadedBytes = max(self.downloadedBytes, bytes)
                        self.progress.doubleValue = max(self.progress.doubleValue, fraction)
                    } else {
                        self.verifyingDownload = true
                        self.refreshDownload()
                    }
                }
            } catch where Task.isCancelled {
                self?.downloadMessage = "下载已取消。"
            } catch {
                self?.downloadMessage = (error as? AudioInputError)?.message ?? "下载或安装失败。请检查网络和磁盘空间后重试。"
            }
            self?.downloadID = nil
            self?.downloadTask = nil
            self?.refreshDownload()
        }
        refreshDownload()
    }

    private func refreshDownload() {
        let installed = SenseVoiceModel.isInstalled(in: modelDirectory)
        let downloading = downloadTask != nil
        let cancelling = downloadTask?.isCancelled == true
        let path = (modelDirectory.path as NSString).abbreviatingWithTildeInPath
        modelPath.stringValue = path
        modelPath.toolTip = modelDirectory.path
        modelPath.setAccessibilityLabel("当前模型目录：\(path)")
        chooseDirectory.isEnabled = !downloading && testTask == nil
        resetDirectory.isEnabled = chooseDirectory.isEnabled && modelDirectory != Configuration.modelDirectory
        localTest.isHidden = !installed || downloading
        localTest.isEnabled = installed && !downloading && testTask == nil
        progress.isHidden = !downloading
        progress.isIndeterminate = downloading && verifyingDownload
        if progress.isIndeterminate { progress.startAnimation(nil) }
        else { progress.stopAnimation(nil) }
        download.isHidden = installed && !downloading
        download.isEnabled = !cancelling && (!downloading || !verifyingDownload) && testTask == nil
        download.title = downloading ? "取消下载" : (downloadMessage == nil ? "下载模型" : "重试下载")
        if downloading {
            if cancelling { modelStatus.stringValue = "正在取消下载…" }
            else if verifyingDownload { modelStatus.stringValue = "正在校验并安装模型…" }
            else { modelStatus.stringValue = "正在下载 SenseVoice Small（约 155 MB）…" }
        } else if installed {
            modelStatus.stringValue = "SenseVoice Small 已安装，可离线听写。"
        } else {
            modelStatus.stringValue = downloadMessage ?? "此目录尚未安装模型。可下载 SenseVoice Small（约 155 MB），或选择已有模型的目录。"
        }
    }

    func windowWillClose(_ notification: Notification) {
        cancelTest()
        key.stringValue = ""
    }
}
