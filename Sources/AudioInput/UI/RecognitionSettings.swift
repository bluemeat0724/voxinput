import AppKit

@MainActor
final class RecognitionSettings: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private typealias Source = Configuration.Source
    private typealias Recognize = ([Float]) async throws -> String

    enum Page: Int, CaseIterable {
        case general, services, enhancement, rewrite, dictionary, memory, about

        var title: String { titleText.string }

        var titleText: InterfaceText {
            switch self {
            case .general: "通用"
            case .services: "模型服务"
            case .enhancement: "双击增强"
            case .rewrite: "双击改写"
            case .dictionary: "词典"
            case .memory: "Memory"
            case .about: "关于"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .services: "cpu"
            case .enhancement: "arrow.triangle.2.circlepath"
            case .rewrite: "wand.and.stars"
            case .dictionary: "book"
            case .memory: "text.alignleft"
            case .about: "info.circle"
            }
        }
    }

    enum ServiceSection: Int, CaseIterable {
        case asr, llm

        var title: String { titleText.string }

        var titleText: InterfaceText {
            switch self {
            case .asr: "ASR 语音识别"
            case .llm: "LLM 大模型"
            }
        }
    }

    enum Destination: Equatable {
        case current
        case asr(Configuration.Source, selectAfterSave: Bool = false)
        case llm
        case rewrite

        var route: (page: Page, section: ServiceSection?)? {
            switch self {
            case .current: nil
            case .asr: (.services, .asr)
            case .llm: (.services, .llm)
            case .rewrite: (.rewrite, nil)
            }
        }
    }

    nonisolated static let defaultPage = Page.general
    private static let pageInset: CGFloat = 24

    private let sidebar = NSTableView()
    private let scroll = NSScrollView()
    private var pages: [NSStackView] = []
    private var page = defaultPage
    private let generalSettings: GeneralSettingsView
    private let serviceTabs = NSSegmentedControl(
        localizedLabels: ServiceSection.allCases.map(\.titleText), target: nil, action: nil
    )
    private let asrSection = NSStackView()
    private let llmSection = NSStackView()
    private var serviceSection = ServiceSection.asr
    private let activeSourceLabel = NSTextField(labelWithString: "")
    private let sources = NSSegmentedControl(
        localizedLabels: Configuration.Source.allCases.map {
            switch $0 {
            case .local: "本地模型"
            case .plan: "Token Plan"
            case .payAsYouGo: "按量付费"
            case .deepSeek: "DeepSeek"
            case .gemini: "Gemini"
            }
        }, target: nil, action: nil
    )
    private let modelPicker = NSPopUpButton()
    private let itn = NSButton(localizedCheckbox: "启用数字格式化和标点（ITN）", target: nil, action: nil)
    private let key = NSSecureTextField()
    private let base = NSTextField()
    private let cloudModel = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let localTestMessage = NSTextField(wrappingLabelWithString: "")
    private let modelStatus = NSTextField(wrappingLabelWithString: "")
    private let modelPath = NSTextField(wrappingLabelWithString: "")
    private let chooseDirectory = NSButton(localizedTitle: "选择目录…", target: nil, action: nil)
    private let resetDirectory = NSButton(localizedTitle: "恢复默认", target: nil, action: nil)
    private let progress = NSProgressIndicator()
    private let download = NSButton(localizedTitle: "下载模型", target: nil, action: nil)
    private let test = NSButton(localizedTitle: "测试转写", target: nil, action: nil)
    private let localTest = NSButton(localizedTitle: "测试转写", target: nil, action: nil)
    private let enableRerecognition = NSButton(localizedCheckbox: "启用云端 ASR 重识别", target: nil, action: nil)
    private let rerecognitionService = NSPopUpButton()
    private let configureServices = NSButton(localizedTitle: "配置服务…", target: nil, action: nil)
    private let enhancementStatus = NSTextField(wrappingLabelWithString: "")
    private let enhancementGesture = NSTextField(wrappingLabelWithString: "")
    private let enableCorrection = NSButton(localizedCheckbox: "启用大模型纠错", target: nil, action: nil)
    private let correctionProvider = NSPopUpButton()
    private let configureCorrection = NSButton(localizedTitle: "管理服务商…", target: nil, action: nil)
    private let correctionStatus = NSTextField(wrappingLabelWithString: "")
    private let rewriteSettings: RewriteSettingsView
    private let correctionSettings: CorrectionSettingsView
    private let useDictionary = NSButton(localizedCheckbox: "使用词典", target: nil, action: nil)
    private let manageDictionary = NSButton(localizedTitle: "管理词典…", target: nil, action: nil)
    private let dictionaryStatus = NSTextField(wrappingLabelWithString: "")
    private let dictionarySettings: DictionarySettingsView
    private let useMemory = NSButton(localizedCheckbox: "使用 Memory", target: nil, action: nil)
    private let manageMemory = NSButton(localizedTitle: "管理 Memory…", target: nil, action: nil)
    private let memoryStatus = NSTextField(wrappingLabelWithString: "")
    private let memorySettings: MemorySettingsView
    private let aboutSettings: AboutSettingsView
    private let save = NSButton(localizedTitle: "保存", target: nil, action: nil)
    private let cloud = NSStackView()
    private let local = NSStackView()

    private let preferences: UserDefaults
    private var model: LocalModel
    private var modelDirectory: URL { model.directory(in: preferences) }
    private let recognizeLocal: Recognize
    private let onSave: (Source, CloudProfile, @escaping Recognize, Bool) throws -> Void
    private let onITNChange: (Bool) -> Void
    private let onLocalModelChange: (LocalModel, URL) throws -> Void
    private let onModelInstalled: () -> Void
    private let onEnhancementChange: (EnhancementSettings) -> Void
    private var enhancement = EnhancementSettings()
    private var cloudSources: [Source] = []
    private var correctionProviders: [CorrectionProvider] = []
    private var correctionProfilesError: InterfaceText?
    private var activeSource = Source.local
    private var source = Source.local
    private var selectOnSave: Source?
    private var cloudDrafts: [Source: CloudProfile] = [:]
    private var testTask: Task<Void, Never>?
    private var editable = true
    private var downloadTask: Task<Void, Never>?
    private var downloadID: UUID?
    private var downloadMessage: InterfaceText?
    private var downloadedBytes: Int64 = 0
    private var verifyingDownload = false
    private var pasteMonitor: Any?
    var isEditing: Bool {
        guard let window else { return false }
        return window.isKeyWindow || NSApp.keyWindow?.sheetParent === window
    }

    init(model: LocalModel, preferences: UserDefaults, mode initialMode: Configuration.Mode, useITN: Bool,
         recognizeLocal: @escaping ([Float]) async throws -> String,
         onSelectSource: @escaping (Configuration.Source) throws -> Void,
         onSave: @escaping (Configuration.Source, CloudProfile, @escaping ([Float]) async throws -> String, Bool) throws -> Void,
         onEditShortcut: @escaping () -> Void,
         onLanguageChange: @escaping () -> Void,
         onModeChange: @escaping (Configuration.Mode) -> Void,
         onITNChange: @escaping (Bool) -> Void,
         onLocalModelChange: @escaping (LocalModel, URL) throws -> Void,
         onModelInstalled: @escaping () -> Void,
         onEnhancementChange: @escaping (EnhancementSettings) -> Void,
         onRewriteChange: @escaping (RewriteSettings) -> Void,
         onEditRewriteShortcut: @escaping () -> Void,
         onSaveRewriteTemplates: @escaping ([RewriteTemplate]) throws -> [RewriteTemplate],
         onSaveCorrectionProviders: @escaping ([CorrectionProvider]) throws -> Void,
         onSaveDictionary: @escaping ([DictionaryEntry]) throws -> [DictionaryEntry],
         onSaveMemory: @escaping (String) throws -> String,
         onPrepareTerminateForUpdate: @escaping () -> Bool) {
        self.model = model
        self.preferences = preferences
        self.recognizeLocal = recognizeLocal
        self.onSave = onSave
        self.onITNChange = onITNChange
        self.onLocalModelChange = onLocalModelChange
        self.onModelInstalled = onModelInstalled
        self.onEnhancementChange = onEnhancementChange
        var openASRServices: (() -> Void)?
        var openLLMServices: (() -> Void)?
        var openEnhancementPage: (() -> Void)?
        var openRewritePage: (() -> Void)?
        var openDictionaryPage: (() -> Void)?
        var openMemoryPage: (() -> Void)?
        var refreshEnhancementAfterMode: (() -> Void)?
        generalSettings = GeneralSettingsView(
            preferences: preferences,
            initialMode: initialMode,
            onSelectSource: onSelectSource,
            onOpenServices: { openASRServices?() },
            onEditShortcut: onEditShortcut,
            onModeChange: { next in
                onModeChange(next)
                refreshEnhancementAfterMode?()
            },
            onLanguageChange: onLanguageChange,
            onEnhancementChange: onEnhancementChange,
            onRewriteChange: onRewriteChange,
            onOpenEnhancement: { openEnhancementPage?() },
            onOpenRewrite: { openRewritePage?() },
            onOpenDictionary: { openDictionaryPage?() },
            onOpenMemory: { openMemoryPage?() }
        )
        rewriteSettings = RewriteSettingsView(
            onSettingsChange: onRewriteChange,
            onEditShortcut: onEditRewriteShortcut,
            onManageProviders: { openLLMServices?() },
            onSaveTemplates: onSaveRewriteTemplates
        )
        correctionSettings = CorrectionSettingsView(onSave: onSaveCorrectionProviders)
        dictionarySettings = DictionarySettingsView(onSave: onSaveDictionary)
        memorySettings = MemorySettingsView(onSave: onSaveMemory)
        aboutSettings = AboutSettingsView(preferences: preferences,
                                          onPrepareTerminateForUpdate: onPrepareTerminateForUpdate)
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let longestTitle = Page.allCases.flatMap { page in
            [InterfaceLanguage.simplifiedChinese, .english].map {
                (page.titleText.string(in: $0) as NSString).size(withAttributes: [.font: font]).width
            }
        }.max() ?? 0
        // The source-list style insets its rows as well as the icon and label padding.
        let sidebarWidth = max(148, ceil(longestTitle) + 72)
        let minimumPageWidth: CGFloat = 528
        let minimumWidth = sidebarWidth + minimumPageWidth + 2 * Self.pageInset + 1
            + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: minimumWidth, height: 460),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        InterfaceCopy.set(window, "title", "设置") { $0.title = $1 }
        window.contentMinSize = NSSize(width: minimumWidth, height: 320)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        openASRServices = { [weak self] in
            guard let self else { return }
            self.open(self.activeSource, destination: .asr(self.activeSource))
        }
        openLLMServices = { [weak self] in self?.openCorrectionSettings() }
        openEnhancementPage = { [weak self] in self?.selectPage(.enhancement) }
        openRewritePage = { [weak self] in self?.selectPage(.rewrite) }
        openDictionaryPage = { [weak self] in self?.selectPage(.dictionary) }
        openMemoryPage = { [weak self] in self?.selectPage(.memory) }
        refreshEnhancementAfterMode = { [weak self] in self?.refreshEnhancementStatus() }

        serviceTabs.target = self
        serviceTabs.action = #selector(switchServiceSection)
        serviceTabs.setLocalizedAccessibilityLabel("模型服务分类")
        sources.target = self
        sources.action = #selector(switchSource)
        sources.setLocalizedAccessibilityLabel("识别来源配置")
        modelPicker.addItems(withTitles: LocalModel.supported.map(\.title))
        modelPicker.selectItem(withTitle: model.title)
        modelPicker.target = self
        modelPicker.action = #selector(changeModel)
        modelPicker.setLocalizedAccessibilityLabel("离线识别模型")
        let modelRow = NSStackView(views: [NSTextField(localizedLabel: "离线模型"), modelPicker])
        modelRow.spacing = 8
        itn.state = useITN ? .on : .off
        itn.target = self
        itn.action = #selector(changeITN)
        itn.setLocalizedAccessibilityHelp("仅适用于本地 SenseVoice。关闭后，数字可能以汉字输出。")
        enableRerecognition.target = self
        enableRerecognition.action = #selector(changeEnhancement(_:))
        rerecognitionService.target = self
        rerecognitionService.action = #selector(changeEnhancement(_:))
        rerecognitionService.setLocalizedAccessibilityLabel("重识别服务")
        rerecognitionService.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureServices.target = self
        configureServices.action = #selector(configureEnhancementService)
        enableCorrection.target = self
        enableCorrection.action = #selector(changeEnhancement(_:))
        correctionProvider.target = self
        correctionProvider.action = #selector(changeEnhancement(_:))
        correctionProvider.setLocalizedAccessibilityLabel("当前纠错服务商")
        correctionProvider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureCorrection.target = self
        configureCorrection.action = #selector(openCorrectionSettings)
        useDictionary.target = self
        useDictionary.action = #selector(changeEnhancement(_:))
        useDictionary.setLocalizedAccessibilityHelp("大模型纠错时发送已保存的词条。")
        manageDictionary.target = self
        manageDictionary.action = #selector(openDictionarySettings)
        useMemory.target = self
        useMemory.action = #selector(changeEnhancement(_:))
        useMemory.setLocalizedAccessibilityHelp("大模型纠错时发送已保存的 Memory。")
        manageMemory.target = self
        manageMemory.action = #selector(openMemorySettings)
        for label in [enhancementStatus, enhancementGesture, correctionStatus, dictionaryStatus, memoryStatus, activeSourceLabel] {
            label.textColor = .secondaryLabelColor
        }
        cloudModel.textColor = .secondaryLabelColor
        for label in [message, localTestMessage] {
            label.textColor = .secondaryLabelColor
            label.isSelectable = true
        }
        localTestMessage.isHidden = true
        modelPath.isSelectable = true
        modelPath.lineBreakMode = .byCharWrapping
        chooseDirectory.setLocalizedAccessibilityLabel("选择模型目录")
        resetDirectory.setLocalizedAccessibilityLabel("恢复默认模型目录")
        let directoryActions = NSStackView(views: [NSTextField(localizedLabel: "模型目录"), chooseDirectory, resetDirectory])
        directoryActions.spacing = 8
        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 1
        progress.setLocalizedAccessibilityLabel("模型下载进度")
        for (button, action) in [(chooseDirectory, #selector(chooseModelDirectory)),
                                 (resetDirectory, #selector(resetModelDirectory)), (download, #selector(downloadModel)),
                                 (test, #selector(testRecognition)), (localTest, #selector(testRecognition)),
                                 (save, #selector(saveProfile))] {
            button.target = self
            button.action = action
        }
        let form = NSGridView(settingsFields: [("Base URL", base), ("API Key", key)])
        let actions = NSStackView(views: [test, save])
        actions.spacing = 8

        for section in [local, cloud, asrSection, llmSection] {
            section.orientation = .vertical
            section.alignment = .leading
            section.spacing = 12
        }
        for view in [form, cloudModel, actions, message] { cloud.addArrangedSubview(view) }
        for view in [modelRow, directoryActions, modelPath, modelStatus, progress, download, itn, localTest, localTestMessage] {
            local.addArrangedSubview(view)
        }
        for view in [activeSourceLabel, sources, local, cloud] { asrSection.addArrangedSubview(view) }
        let llmSummary = NSTextField(localizedWrappingLabel: "用于「双击增强」的大模型纠错和「双击改写」。")
        llmSummary.textColor = .secondaryLabelColor
        for view in [llmSummary, correctionSettings] { llmSection.addArrangedSubview(view) }

        let serviceLabel = NSTextField(localizedLabel: "重识别服务")
        let serviceRow = NSStackView(views: [rerecognitionService, configureServices])
        serviceRow.spacing = 8
        let retention = NSTextField(localizedWrappingLabel: "启用后，新录制的本地听写音频在内存中保留 5 分钟。")
        retention.textColor = .secondaryLabelColor
        let correctionRow = NSStackView(views: [NSTextField(localizedLabel: "纠错服务商"), correctionProvider, configureCorrection])
        correctionRow.spacing = 8
        let dictionaryRow = NSStackView(views: [useDictionary, manageDictionary])
        dictionaryRow.spacing = 8
        let memoryRow = NSStackView(views: [useMemory, manageMemory])
        memoryRow.spacing = 8
        let separator = NSBox()
        separator.boxType = .separator
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true
        pages = [
            makePage(.general, with: [generalSettings], fill: [generalSettings]),
            makePage(.services, with: [serviceTabs, asrSection, llmSection], fill: [serviceTabs, asrSection, llmSection]),
            makePage(.enhancement, with: [enableRerecognition, serviceLabel, serviceRow, enhancementStatus, retention, separator,
                                         enableCorrection, correctionRow, correctionStatus, dictionaryRow,
                                         dictionaryStatus, memoryRow, memoryStatus, enhancementGesture],
                     fill: [enhancementStatus, retention, separator, correctionStatus, dictionaryStatus, memoryStatus,
                            enhancementGesture]),
            makePage(.rewrite, with: [rewriteSettings], fill: [rewriteSettings]),
            makePage(.dictionary, with: [dictionarySettings], fill: [dictionarySettings]),
            makePage(.memory, with: [memorySettings], fill: [memorySettings]),
            makePage(.about, with: [aboutSettings], fill: [aboutSettings]),
        ]
        pages[Page.enhancement.rawValue].setCustomSpacing(6, after: serviceLabel)
        NSLayoutConstraint.activate([
            sources.widthAnchor.constraint(equalTo: asrSection.widthAnchor),
            local.widthAnchor.constraint(equalTo: asrSection.widthAnchor),
            cloud.widthAnchor.constraint(equalTo: asrSection.widthAnchor),
            llmSummary.widthAnchor.constraint(equalTo: llmSection.widthAnchor),
            correctionSettings.widthAnchor.constraint(equalTo: llmSection.widthAnchor),
            serviceRow.widthAnchor.constraint(lessThanOrEqualTo: pages[Page.enhancement.rawValue].widthAnchor),
            correctionRow.widthAnchor.constraint(lessThanOrEqualTo: pages[Page.enhancement.rawValue].widthAnchor),
            form.widthAnchor.constraint(equalTo: cloud.widthAnchor),
            message.widthAnchor.constraint(equalTo: cloud.widthAnchor),
            localTestMessage.widthAnchor.constraint(equalTo: local.widthAnchor),
            modelStatus.widthAnchor.constraint(equalTo: local.widthAnchor),
            modelPath.widthAnchor.constraint(equalTo: local.widthAnchor),
            progress.widthAnchor.constraint(equalTo: local.widthAnchor),
        ])
        selectServiceSection(.asr, force: true)
        installPages(in: window, sidebarWidth: sidebarWidth)
        refreshRerecognitionServices()
        refreshCorrectionProviders()
    }

    required init?(coder: NSCoder) { nil }

    func refreshLanguage() { rewriteSettings.refreshLanguage() }

    private func makePage(_ page: Page, with views: [NSView], fill: [NSView] = []) -> NSStackView {
        let heading = NSTextField(localizedLabel: page.titleText)
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let stack = NSStackView(views: [heading] + views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(20, after: heading)
        for view in fill { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private func installPages(in window: NSWindow, sidebarWidth: CGFloat) {
        sidebar.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SettingsPage")))
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        sidebar.rowHeight = 30
        sidebar.allowsEmptySelection = false
        sidebar.delegate = self
        sidebar.dataSource = self
        sidebar.setLocalizedAccessibilityLabel("设置页面")
        let navigation = NSScrollView()
        navigation.documentView = sidebar
        navigation.drawsBackground = false
        let divider = NSBox(frame: NSRect(x: 0, y: 0, width: 1, height: 100))
        divider.boxType = .separator
        divider.setContentHuggingPriority(.defaultLow, for: .vertical)
        let document = SettingsDocumentView()
        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let content = NSView()
        window.contentView = content
        for view in [navigation, divider, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        let body = NSStackView(views: pages)
        body.orientation = .vertical
        body.alignment = .leading
        body.translatesAutoresizingMaskIntoConstraints = false
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(body)
        NSLayoutConstraint.activate([
            navigation.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navigation.topAnchor.constraint(equalTo: content.topAnchor),
            navigation.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            navigation.widthAnchor.constraint(equalToConstant: sidebarWidth),
            divider.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            scroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            body.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Self.pageInset),
            body.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -Self.pageInset),
            body.topAnchor.constraint(equalTo: document.topAnchor, constant: 22),
            body.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -22),
        ] + pages.map { $0.widthAnchor.constraint(equalTo: body.widthAnchor) })
        window.initialFirstResponder = sidebar
        sidebar.reloadData()
        selectPage(Self.defaultPage, force: true)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { Page.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let page = Page.allCases[row]
        let cell = NSTableCellView()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
        icon.setAccessibilityElement(false)
        let label = NSTextField(localizedLabel: page.titleText)
        cell.textField = label
        cell.imageView = icon
        let rowContent = NSStackView(views: [icon, label])
        rowContent.spacing = 8
        rowContent.alignment = .centerY
        rowContent.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(rowContent)
        NSLayoutConstraint.activate([
            rowContent.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 9),
            rowContent.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
            rowContent.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 17),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let selected = Page(rawValue: sidebar.selectedRow) else { return }
        if selected != page { showPage(selected) }
    }

    private func selectPage(_ page: Page, force: Bool = false) {
        let row = page.rawValue
        let needsRowChange = sidebar.selectedRow != row
        if needsRowChange {
            sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        if force || self.page != page {
            showPage(page)
        }
    }

    private func showPage(_ page: Page) {
        if page != self.page {
            window?.makeFirstResponder(sidebar)
            cancelTest()
            rewriteSettings.cancelTest()
            correctionSettings.cancelTest()
        }
        self.page = page
        for (index, view) in pages.enumerated() { view.isHidden = index != page.rawValue }
        updateSaveKeyEquivalent()
        scroll.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        window?.recalculateKeyViewLoop()
    }

    @objc private func switchServiceSection() {
        guard let next = ServiceSection(rawValue: serviceTabs.selectedSegment) else { return }
        selectServiceSection(next)
    }

    private func selectServiceSection(_ next: ServiceSection, force: Bool = false) {
        serviceTabs.selectedSegment = next.rawValue
        guard force || serviceSection != next else { return }
        if !force {
            window?.makeFirstResponder(page == .services ? serviceTabs : sidebar)
            cancelTest()
            correctionSettings.cancelTest()
        }
        serviceSection = next
        asrSection.isHidden = next != .asr
        llmSection.isHidden = next != .llm
        updateSaveKeyEquivalent()
        if !force, page == .services {
            scroll.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            window?.recalculateKeyViewLoop()
        }
    }

    private func updateSaveKeyEquivalent() {
        save.keyEquivalent = page == .services && serviceSection == .asr && source != .local ? "\r" : ""
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard pasteMonitor == nil else { return }
        // In a menu-bar app, Command-V does not always reach the Edit menu.
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, let target = event.window ?? NSApp.keyWindow,
                  target.isKeyWindow, target === window || target.sheetParent === window,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  let editor = target.firstResponder as? NSText,
                  editor === self.key.currentEditor() || editor === self.base.currentEditor()
                      || self.rewriteSettings.handlesPaste(in: editor)
                      || self.correctionSettings.handlesPaste(in: editor)
                      || self.dictionarySettings.handlesPaste(in: editor)
                      || self.memorySettings.handlesPaste(in: editor) else { return event }
            editor.paste(nil)
            return nil
        }
    }

    func update(source: Configuration.Source, shortcut: String, enhancement: EnhancementSettings,
                rewrite: RewriteSettings, rewriteTemplates: [RewriteTemplate], rewriteTemplatesError: InterfaceText?,
                rewriteShortcutError: InterfaceText?,
                cloudSources: [Configuration.Source], correctionProviders: [CorrectionProvider],
                correctionProfilesError: InterfaceText?, dictionaryEntries: [DictionaryEntry],
                dictionaryError: InterfaceText?, memory: String, memoryError: InterfaceText?, editable: Bool) {
        activeSource = source
        if self.editable != editable {
            self.editable = editable
            if !editable, self.source == .local, testTask != nil { cancelTest() }
            localTest.isEnabled = editable && !localTest.isHidden && testTask == nil
        }
        activeSourceLabel.setText("当前识别来源  \(source.titleText)")
        let refreshASR = self.enhancement.cloudASRSource != enhancement.cloudASRSource || self.cloudSources != cloudSources
        let refreshCorrection = self.enhancement.correctionProviderID != enhancement.correctionProviderID
            || self.correctionProviders != correctionProviders
        self.enhancement = enhancement
        self.cloudSources = cloudSources
        self.correctionProviders = correctionProviders
        self.correctionProfilesError = correctionProfilesError
        if refreshASR { refreshRerecognitionServices() }
        if refreshCorrection { refreshCorrectionProviders() }
        generalSettings.update(
            source: source,
            shortcut: shortcut,
            enhancement: enhancement,
            rewrite: rewrite,
            rewriteTemplates: rewriteTemplates,
            rewriteShortcutError: rewriteShortcutError,
            cloudSources: cloudSources,
            correctionProviders: correctionProviders,
            correctionProfilesError: correctionProfilesError,
            editable: editable
        )
        rewriteSettings.update(
            settings: rewrite,
            templates: rewriteTemplates,
            templatesError: rewriteTemplatesError,
            shortcutError: rewriteShortcutError,
            providers: correctionProviders,
            correctionProviderID: enhancement.correctionProviderID,
            providersError: correctionProfilesError,
            editable: editable
        )
        correctionSettings.update(providers: correctionProviders, loadError: correctionProfilesError, editable: editable)
        dictionarySettings.update(entries: dictionaryEntries, loadError: dictionaryError, editable: editable)
        memorySettings.update(content: memory, loadError: memoryError, editable: editable)
        aboutSettings.update(editable: editable)
        enableCorrection.state = enhancement.correctionEnabled ? .on : .off
        enableCorrection.isEnabled = editable
        correctionProvider.isEnabled = editable && correctionProvider.numberOfItems > 1
        configureCorrection.isEnabled = editable
        useDictionary.state = enhancement.dictionaryEnabled ? .on : .off
        useDictionary.isEnabled = editable && enhancement.correctionEnabled
        manageDictionary.isEnabled = editable
        useMemory.state = enhancement.memoryEnabled ? .on : .off
        useMemory.isEnabled = editable && enhancement.correctionEnabled
        manageMemory.isEnabled = editable
        enableRerecognition.state = enhancement.cloudASREnabled ? .on : .off
        enableRerecognition.isEnabled = editable
        rerecognitionService.isEnabled = editable && !cloudSources.isEmpty
        configureServices.isEnabled = editable
        refreshEnhancementStatus()
    }

    func open(_ currentSource: Configuration.Source, destination: Destination = .current) {
        let visible = window?.isVisible == true
        if !visible {
            rewriteSettings.resetDrafts()
            correctionSettings.resetDrafts()
        }
        switch destination {
        case .asr(let target, let selectAfterSave):
            selectOnSave = selectAfterSave ? target : nil
            loadSource(target, keepDraft: visible)
            selectServiceSection(.asr)
            selectPage(.services)
        case .llm:
            if !visible {
                selectOnSave = nil
                loadSource(currentSource, keepDraft: false)
            }
            selectServiceSection(.llm)
            selectPage(.services)
        case .rewrite:
            if !visible {
                selectOnSave = nil
                loadSource(currentSource, keepDraft: false)
            }
            selectPage(.rewrite)
        case .current:
            if !visible {
                selectOnSave = nil
                loadSource(currentSource, keepDraft: false)
            }
        }
        showWindow(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func switchSource() {
        guard Source.allCases.indices.contains(sources.selectedSegment) else { return }
        loadSource(Source.allCases[sources.selectedSegment], keepDraft: true)
    }

    private func loadSource(_ next: Source, keepDraft: Bool) {
        window?.makeFirstResponder(page == .services && serviceSection == .asr ? sources : sidebar)
        if keepDraft, source != .local {
            cloudDrafts[source] = CloudProfile(key: key.stringValue, baseURL: base.stringValue)
        }
        cancelTest()
        source = next
        sources.selectedSegment = Source.allCases.firstIndex(of: source) ?? 0
        updateSaveKeyEquivalent()
        local.isHidden = source != .local
        cloud.isHidden = source == .local
        guard source != .local else {
            refreshDownload()
            return
        }
        InterfaceCopy.set(save, "title", selectOnSave == source ? "保存并切换" : "保存") { $0.title = $1 }
        key.stringValue = ""
        base.stringValue = source.defaultBaseURL
        base.isEditable = source == .plan || source == .payAsYouGo
        base.toolTip = base.isEditable ? nil : base.stringValue
        cloudModel.setText("模型  \(source == .gemini ? GeminiRecognizer.defaultModel : QwenRecognizer.defaultModel)")
        cloudModel.isHidden = source == .deepSeek
        message.setText("测试会向\(source.titleText)发送一段示例音频。")
        do {
            if let profile = try cloudDrafts[source] ?? CloudProfile.load(source) {
                key.stringValue = profile.key
                if base.isEditable { base.stringValue = profile.baseURL }
            }
        } catch {
            message.setText(InterfaceText(error: error))
        }
    }

    @objc private func changeITN() {
        localTestMessage.isHidden = true
        onITNChange(itn.state == .on)
    }

    @objc private func changeEnhancement(_ sender: NSControl) {
        var next = enhancement
        switch sender {
        case enableRerecognition: next.cloudASREnabled = enableRerecognition.state == .on
        case rerecognitionService:
            next.cloudASRSource = rerecognitionService.selectedItem?.representedObject as? Source
        case enableCorrection: next.correctionEnabled = enableCorrection.state == .on
        case useDictionary: next.dictionaryEnabled = useDictionary.state == .on
        case useMemory: next.memoryEnabled = useMemory.state == .on
        case correctionProvider: next.correctionProviderID = correctionProvider.selectedItem?.representedObject as? UUID
        default: return
        }
        onEnhancementChange(next)
    }

    @objc private func configureEnhancementService() {
        let target = enhancement.cloudASRSource ?? .plan
        open(target, destination: .asr(target))
    }

    @objc private func openCorrectionSettings() {
        selectServiceSection(.llm)
        selectPage(.services)
    }

    @objc private func openDictionarySettings() { selectPage(.dictionary) }

    @objc private func openMemorySettings() { selectPage(.memory) }

    private func refreshRerecognitionServices() {
        rerecognitionService.removeAllItems()
        rerecognitionService.addLocalizedItem("选择服务")
        var selectedIndex = 0
        for candidate in Source.allCases where candidate != .local {
            let saved = cloudSources.contains(candidate)
            guard saved || candidate == enhancement.cloudASRSource else { continue }
            let title = saved ? candidate.titleText : "\(candidate.titleText)（待配置）"
            rerecognitionService.addLocalizedItem(title).representedObject = candidate
            if candidate == enhancement.cloudASRSource { selectedIndex = rerecognitionService.numberOfItems - 1 }
        }
        rerecognitionService.selectItem(at: selectedIndex)
    }

    private func refreshCorrectionProviders() {
        correctionProvider.removeAllItems()
        correctionProvider.addLocalizedItem("选择服务商")
        var selectedIndex = 0
        for provider in correctionProviders {
            correctionProvider.addChoice(provider.name, value: provider.id)
            if provider.id == enhancement.correctionProviderID { selectedIndex = correctionProvider.numberOfItems - 1 }
        }
        correctionProvider.selectItem(at: selectedIndex)
    }

    private func refreshEnhancementStatus() {
        if activeSource != .local {
            enhancementStatus.stringValue = localized("云端 ASR 重识别仅适用于本地听写。")
        } else if let service = enhancement.cloudASRSource, cloudSources.contains(service) {
            enhancementStatus.stringValue = localized("重识别时，录音将发送至\(service.title)。")
        } else {
            enhancementStatus.stringValue = localized("待配置。请在「模型服务」中保存云端语音识别服务，再选择音频接收方。")
        }
        if let correctionProfilesError {
            correctionStatus.stringValue = correctionProfilesError.string
        } else if let id = enhancement.correctionProviderID, let provider = correctionProviders.first(where: { $0.id == id }),
                  let host = (try? provider.endpoint())?.host {
            var data = [localized("转写")]
            if enhancement.usesDictionary && dictionarySettings.hasSavedEntries { data.append(localized("词典")) }
            if enhancement.usesMemory && memorySettings.hasSavedContent { data.append("Memory") }
            correctionStatus.stringValue = localized("\(data.joined(separator: localized("、")))将发送至\(provider.name)（\(host)）。")
        } else {
            correctionStatus.stringValue = localized("待配置。请在「模型服务」中配置大模型服务商并在此选择。")
        }
        dictionaryStatus.isHidden = !enhancement.usesDictionary || dictionarySettings.hasSavedEntries
        dictionaryStatus.stringValue = localized(dictionarySettings.loadError == nil ? "待配置。请添加词条。" : "词典读取失败。")
        memoryStatus.isHidden = !enhancement.usesMemory || memorySettings.hasSavedContent
        memoryStatus.stringValue = localized(memorySettings.loadError == nil ? "待配置。请填写 Memory。" : "Memory 读取失败。")
        if generalSettings.selectedMode == .toggle {
            enhancementGesture.stringValue = localized("听写完成后 20 秒内可双击快捷键，或在 5 分钟内从菜单选「增强上次听写」。")
        } else {
            enhancementGesture.stringValue = localized("听写完成后，从菜单选「增强上次听写」。")
        }
        if activeSource == .local, enhancement.cloudASREnabled, enhancement.correctionEnabled {
            enhancementGesture.stringValue += localized("\n两项都可用时，先重识别，再纠错。")
        }
    }

    @objc private func saveProfile() {
        do {
            window?.makeFirstResponder(nil)
            let (profile, recognizer) = try editedProfile()
            try onSave(source, profile, recognizer, selectOnSave == source)
            cloudDrafts[source] = nil
            if selectOnSave == source { selectOnSave = nil }
            key.stringValue = profile.key
            base.stringValue = profile.baseURL
            InterfaceCopy.set(save, "title", "保存") { $0.title = $1 }
            message.setText("已保存\(source.titleText)。")
        } catch {
            message.setText(InterfaceText(error: error))
        }
    }

    @objc private func testRecognition() {
        guard testTask == nil else { return }
        let testingLocally = source == .local
        if testingLocally {
            guard editable, downloadTask == nil, model.isInstalled(in: modelDirectory) else { return }
        }
        let feedback = testingLocally ? localTestMessage : message
        feedback.isHidden = false
        do {
            window?.makeFirstResponder(nil)
            let recognizer = testingLocally ? recognizeLocal : try editedProfile().1
            guard let sample = Bundle.main.url(forResource: "recognition-test", withExtension: "wav") else {
                throw AudioInputError("找不到随应用附带的测试音频。")
            }
            let samplePath = sample.path
            feedback.setText("正在转写示例音频…")
            testTask = Task { [weak self, weak feedback] in
                let started = ProcessInfo.processInfo.systemUptime
                let result: InterfaceText
                do {
                    let samples = try await Task.detached(priority: .userInitiated) {
                        try LocalRecognizer.readWAV(samplePath)
                    }.value
                    try Task.checkCancellation()
                    let text = try await recognizer(samples)
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw AudioInputError("未识别到语音。", reason: .noSpeech)
                    }
                    result = "转写成功：\(text)"
                } catch {
                    result = InterfaceText(error: error)
                }
                guard !Task.isCancelled else { return }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                feedback?.setText("耗时 \(String(format: "%.2f", elapsed)) 秒 · \(result)")
                self?.testTask = nil
                self?.updateTestControls()
            }
            updateTestControls()
        } catch {
            feedback.setText(InterfaceText(error: error))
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
        guard testTask != nil || !localTestMessage.isHidden else { return }
        let hadTask = testTask != nil
        testTask?.cancel()
        testTask = nil
        localTestMessage.isHidden = true
        if hadTask { updateTestControls() }
    }

    @objc private func chooseModelDirectory() {
        guard downloadTask == nil, testTask == nil, let window else { return }
        let panel = NSOpenPanel()
        panel.title = localized("选择\(model.title)模型目录")
        panel.prompt = localized("选择目录")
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

    @objc private func resetModelDirectory() { changeModelDirectory(to: model.defaultDirectory) }

    @objc private func changeModel() {
        let index = modelPicker.indexOfSelectedItem
        guard LocalModel.supported.indices.contains(index) else { return }
        let selected = LocalModel.supported[index]
        changeLocalModel(to: selected, directory: selected.directory(in: preferences))
    }

    private func changeModelDirectory(to directory: URL) {
        changeLocalModel(to: model, directory: directory)
    }

    private func changeLocalModel(to selected: LocalModel, directory: URL) {
        guard downloadTask == nil, testTask == nil, selected != model || directory != modelDirectory else { return }
        do {
            try onLocalModelChange(selected, directory)
            model = selected
            downloadMessage = nil
            localTestMessage.isHidden = true
            refreshDownload()
        } catch {
            modelPicker.selectItem(withTitle: model.title)
            modelStatus.setText(InterfaceText(error: error))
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
        downloadTask = Task { [weak self, model, modelDirectory] in
            let speed = Task { [weak self] in
                var previousBytes: Int64 = 0
                var sampledAt = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    guard let self, self.downloadID == id, self.downloadTask?.isCancelled == false,
                          !self.verifyingDownload else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let elapsed = now - sampledAt
                    let delta = max(0, self.downloadedBytes - previousBytes)
                    let rawRate = elapsed > 0 ? Double(delta) / elapsed : 0
                    let bytesPerSecond = rawRate.isFinite && rawRate >= 0 && rawRate <= Double(Int64.max)
                        ? Int64(rawRate) : 0
                    sampledAt = now
                    previousBytes = self.downloadedBytes
                    let rate = ByteCountFormatter.string(fromByteCount: bytesPerSecond, countStyle: .decimal)
                    let percent = Int(self.progress.doubleValue * 100)
                    self.modelStatus.setText("正在下载 \(model.title)… \(percent)% · \(rate)/s")
                }
            }
            defer { speed.cancel() }
            do {
                try await model.download(to: modelDirectory) { [weak self] fraction, bytes in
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
                self?.onModelInstalled()
            } catch where Task.isCancelled {
                self?.downloadMessage = "下载已取消。"
            } catch {
                self?.downloadMessage = (error as? AudioInputError)?.text ?? "下载或安装失败。请检查网络和磁盘空间后重试。"
            }
            self?.downloadID = nil
            self?.downloadTask = nil
            self?.refreshDownload()
        }
        refreshDownload()
    }

    private func refreshDownload() {
        let installed = model.isInstalled(in: modelDirectory)
        let downloading = downloadTask != nil
        let cancelling = downloadTask?.isCancelled == true
        let path = (modelDirectory.path as NSString).abbreviatingWithTildeInPath
        modelPath.stringValue = path
        modelPath.toolTip = modelDirectory.path
        modelPath.setLocalizedAccessibilityLabel("当前模型目录：\(path)")
        modelPicker.isEnabled = !downloading && testTask == nil
        itn.isHidden = !model.supportsITN
        chooseDirectory.isEnabled = modelPicker.isEnabled
        resetDirectory.isEnabled = chooseDirectory.isEnabled && modelDirectory != model.defaultDirectory
        localTest.isHidden = !installed || downloading
        localTest.isEnabled = editable && installed && !downloading && testTask == nil
        progress.isHidden = !downloading
        progress.isIndeterminate = downloading && verifyingDownload
        if progress.isIndeterminate { progress.startAnimation(nil) }
        else { progress.stopAnimation(nil) }
        download.isHidden = installed && !downloading
        download.isEnabled = !cancelling && (!downloading || !verifyingDownload) && testTask == nil
        InterfaceCopy.set(download, "title", downloading ? "取消下载" : (downloadMessage == nil ? "下载模型" : "重试下载")) { $0.title = $1 }
        let archiveSize = ByteCountFormatter.string(fromByteCount: model.downloadBytes, countStyle: .decimal)
        if downloading {
            if cancelling { modelStatus.setText("正在取消下载…") }
            else if verifyingDownload { modelStatus.setText("正在校验并安装模型…") }
            else { modelStatus.setText("正在下载 \(model.title)（约 \(archiveSize)）…") }
        } else if installed {
            modelStatus.setText("\(model.title) 已安装，可离线听写。")
        } else {
            if model == .senseVoiceCoreML, LocalModel.senseVoice.isInstalled(in: LocalModel.senseVoice.directory(in: preferences)) {
                modelStatus.setText(downloadMessage ?? "Core ML 尚未安装。下载完成前，听写使用 SenseVoice ONNX。")
            } else {
                modelStatus.setText(downloadMessage ?? "此目录尚未安装模型。可下载 \(model.title)（约 \(archiveSize)），或选择已有模型的目录。")
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
        cancelTest()
        generalSettings.clearErrors()
        rewriteSettings.resetDrafts()
        correctionSettings.clearFields()
        dictionarySettings.cancelEditing()
        memorySettings.resetDrafts()
        cloudDrafts.removeAll()
        key.stringValue = ""
        base.stringValue = ""
    }

    static func checkLocalizedLayout() throws {
        _ = NSApplication.shared
        let suite = "VoxInput.SettingsLayout.\(UUID())"
        guard let preferences = UserDefaults(suiteName: suite) else {
            throw AudioInputError("Could not create settings layout preferences.")
        }
        defer { preferences.removePersistentDomain(forName: suite) }
        let settings = InterfaceLanguage.$override.withValue(.simplifiedChinese) {
            RecognitionSettings(
                model: .senseVoiceCoreML, preferences: preferences, mode: .toggle, useITN: true,
                recognizeLocal: { _ in "" }, onSelectSource: { _ in }, onSave: { _, _, _, _ in },
                onEditShortcut: {}, onLanguageChange: {}, onModeChange: { _ in }, onITNChange: { _ in },
                onLocalModelChange: { _, _ in }, onModelInstalled: {}, onEnhancementChange: { _ in },
                onRewriteChange: { _ in }, onEditRewriteShortcut: {}, onSaveRewriteTemplates: { $0 },
                onSaveCorrectionProviders: { _ in }, onSaveDictionary: { $0 }, onSaveMemory: { $0 },
                onPrepareTerminateForUpdate: { false }
            )
        }
        guard let window = settings.window, let content = window.contentView else {
            throw AudioInputError("Could not open the settings layout fixture.")
        }
        try settings.rewriteSettings.checkMissingProvider()
        try settings.aboutSettings.checkUpdateCancellation()
        window.setContentSize(window.contentMinSize)
        var clipped: [String] = []
        func check(_ view: NSView, width: CGFloat) {
            guard !view.isHidden else { return }
            if let control = view as? NSControl {
                let title: String
                let required: CGFloat
                if let popup = control as? NSPopUpButton {
                    title = popup.titleOfSelectedItem ?? ""
                    required = popup.intrinsicContentSize.width
                } else if let button = control as? NSButton {
                    title = button.title
                    required = button.intrinsicContentSize.width
                } else if let segments = control as? NSSegmentedControl {
                    title = (0..<segments.segmentCount).compactMap { segments.label(forSegment: $0) }.joined(separator: " / ")
                    required = segments.intrinsicContentSize.width
                } else if let label = control as? NSTextField, !label.isEditable, let cell = label.cell {
                    if cell.wraps {
                        let bounds = NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000)
                        if !label.stringValue.isEmpty && cell.cellSize(forBounds: bounds).height > label.bounds.height + 2 {
                            clipped.append(label.stringValue)
                        }
                        return
                    }
                    title = label.stringValue
                    required = label.intrinsicContentSize.width
                } else {
                    return
                }
                let frame = view.convert(view.bounds, to: content)
                if !title.isEmpty && (min(view.bounds.width, width) + 2 < required || frame.maxX > content.bounds.maxX + 2) {
                    clipped.append("\(title) [\(Int(view.bounds.width))/\(Int(required))]")
                }
            } else if !(view is NSScrollView) {
                for child in view.subviews { check(child, width: width) }
            }
        }
        for language in [InterfaceLanguage.english, .simplifiedChinese] {
            InterfaceLanguage.$override.withValue(language) {
                InterfaceCopy.refresh()
                settings.refreshLanguage()
                settings.loadSource(.local, keepDraft: false)
                settings.modelPath.stringValue = "~/Library/Application Support/VoxInput/Models/SenseVoice/sensevoice-small-coreml-int8-english-offline-dictation"
                settings.update(source: .payAsYouGo, shortcut: Configuration.defaultHotKey,
                                enhancement: EnhancementSettings(cloudASREnabled: true, cloudASRSource: .payAsYouGo),
                                rewrite: RewriteSettings(), rewriteTemplates: RewriteTemplate.defaults,
                                rewriteTemplatesError: nil, rewriteShortcutError: nil, cloudSources: [],
                                correctionProviders: [], correctionProfilesError: nil, dictionaryEntries: [],
                                dictionaryError: nil, memory: "", memoryError: nil, editable: true)
                for row in Page.allCases.indices {
                    let cell = settings.sidebar.view(atColumn: 0, row: row, makeIfNecessary: true)
                    cell?.layoutSubtreeIfNeeded()
                    if let cell { check(cell, width: cell.bounds.width) }
                }
                for page in Page.allCases {
                    settings.selectPage(page, force: true)
                    let sections: [ServiceSection] = page == .services ? [.asr, .llm] : [.asr]
                    for section in sections {
                        if page == .services { settings.selectServiceSection(section, force: true) }
                        content.layoutSubtreeIfNeeded()
                        let pageView = settings.pages[page.rawValue]
                        check(pageView, width: pageView.bounds.width)
                        if page == .services, section == .asr {
                            settings.local.isHidden = true
                            settings.cloud.isHidden = false
                            settings.save.title = localized("保存并切换")
                            content.layoutSubtreeIfNeeded()
                            check(pageView, width: pageView.bounds.width)
                        }
                    }
                }
            }
        }
        guard clipped.isEmpty else {
            throw AudioInputError(.verbatim("Settings labels clipped: \(clipped.joined(separator: ", "))"))
        }
    }

    nonisolated static func selfCheck() throws {
        guard defaultPage == .general else {
            throw AudioInputError("Settings window must open to General by default.")
        }
        let expectedPages = ["通用", "模型服务", "双击增强", "双击改写", "词典", "Memory", "关于"]
        guard Page.allCases.map(\.title) == expectedPages else {
            throw AudioInputError("Settings sidebar pages must present unified Model Services without separate Recognition/Correction pages.")
        }
        guard ServiceSection.allCases.map(\.title) == ["ASR 语音识别", "LLM 大模型"] else {
            throw AudioInputError("Model Services page must contain ASR and LLM sections.")
        }
        guard let asrRoute = Destination.asr(.plan).route, asrRoute.page == .services, asrRoute.section == .asr,
              let llmRoute = Destination.llm.route, llmRoute.page == .services, llmRoute.section == .llm,
              let rewriteRoute = Destination.rewrite.route, rewriteRoute.page == .rewrite, rewriteRoute.section == nil,
              Destination.current.route == nil else {
            throw AudioInputError("Settings navigation destinations did not route to the expected pages and sections.")
        }
    }
}

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

extension NSGridView {
    convenience init(settingsFields: [(InterfaceText, NSTextField)]) {
        let rows: [[NSView]] = settingsFields.map { title, field in
            field.setLocalizedAccessibilityLabel(title)
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.isAutomaticTextCompletionEnabled = false
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return [NSTextField(localizedLabel: title), field]
        }
        self.init(views: rows)
        rowSpacing = 10
        sizeLabelColumn(for: settingsFields.map(\.0))
    }

    func sizeLabelColumn(for titles: [InterfaceText]) {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let width = titles.flatMap { title in
            [InterfaceLanguage.simplifiedChinese, .english].map {
                (title.string(in: $0) as NSString).size(withAttributes: [.font: font]).width
            }
        }.max() ?? 0
        column(at: 0).width = ceil(width) + 6
        columnSpacing = 12
        rowAlignment = .firstBaseline
        column(at: 0).xPlacement = .leading
        column(at: 1).xPlacement = .fill
    }
}
