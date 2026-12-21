import AppKit

@MainActor
final class GeneralSettingsView: NSStackView {
    struct Summary: Equatable {
        let rerecognition: String
        let correction: String
        let rewrite: String
        let rewriteIsWarning: Bool
    }

    private let sourcePicker = NSPopUpButton()
    private let openServices = NSButton(localizedTitle: "模型服务…", target: nil, action: nil)
    private let sourceError = NSTextField(wrappingLabelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let editShortcut = NSButton(localizedTitle: "修改快捷键…", target: nil, action: nil)
    private let modePicker = NSPopUpButton()
    private let periodPicker = NSPopUpButton()
    private let languagePicker = NSPopUpButton()
    private let glow = NSButton(localizedCheckbox: "使用轻微边缘光效提示录音开始和结束", target: nil, action: nil)

    private let enableRerecognition = NSButton(localizedCheckbox: "云端 ASR 重识别", target: nil, action: nil)
    private let configureRerecognition = NSButton(localizedTitle: "配置…", target: nil, action: nil)
    private let rerecognitionSummary = NSTextField(wrappingLabelWithString: "")

    private let enableCorrection = NSButton(localizedCheckbox: "大模型纠错", target: nil, action: nil)
    private let configureCorrection = NSButton(localizedTitle: "配置…", target: nil, action: nil)
    private let correctionSummary = NSTextField(wrappingLabelWithString: "")

    private let useDictionary = NSButton(localizedCheckbox: "使用词典", target: nil, action: nil)
    private let manageDictionary = NSButton(localizedTitle: "管理…", target: nil, action: nil)
    private let useMemory = NSButton(localizedCheckbox: "使用 Memory", target: nil, action: nil)
    private let manageMemory = NSButton(localizedTitle: "管理…", target: nil, action: nil)

    private let enableRewrite = NSButton(localizedCheckbox: "双击改写", target: nil, action: nil)
    private let configureRewrite = NSButton(localizedTitle: "配置…", target: nil, action: nil)
    private let rewriteSummary = NSTextField(wrappingLabelWithString: "")

    private let preferences: UserDefaults
    private let onSelectSource: (Configuration.Source) throws -> Void
    private let onOpenServices: () -> Void
    private let onEditShortcut: () -> Void
    private let onModeChange: (Configuration.Mode) -> Void
    private let onLanguageChange: () -> Void
    private let onEnhancementChange: (EnhancementSettings) -> Void
    private let onRewriteChange: (RewriteSettings) -> Void
    private let onOpenEnhancement: () -> Void
    private let onOpenRewrite: () -> Void
    private let onOpenDictionary: () -> Void
    private let onOpenMemory: () -> Void

    private var activeSource = Configuration.Source.local
    private var cloudSources: [Configuration.Source] = []
    private var enhancement = EnhancementSettings()
    private var rewrite = RewriteSettings()

    init(
        preferences: UserDefaults,
        initialMode: Configuration.Mode,
        onSelectSource: @escaping (Configuration.Source) throws -> Void,
        onOpenServices: @escaping () -> Void,
        onEditShortcut: @escaping () -> Void,
        onModeChange: @escaping (Configuration.Mode) -> Void,
        onLanguageChange: @escaping () -> Void,
        onEnhancementChange: @escaping (EnhancementSettings) -> Void,
        onRewriteChange: @escaping (RewriteSettings) -> Void,
        onOpenEnhancement: @escaping () -> Void,
        onOpenRewrite: @escaping () -> Void,
        onOpenDictionary: @escaping () -> Void,
        onOpenMemory: @escaping () -> Void
    ) {
        self.preferences = preferences
        self.onSelectSource = onSelectSource
        self.onOpenServices = onOpenServices
        self.onEditShortcut = onEditShortcut
        self.onModeChange = onModeChange
        self.onLanguageChange = onLanguageChange
        self.onEnhancementChange = onEnhancementChange
        self.onRewriteChange = onRewriteChange
        self.onOpenEnhancement = onOpenEnhancement
        self.onOpenRewrite = onOpenRewrite
        self.onOpenDictionary = onOpenDictionary
        self.onOpenMemory = onOpenMemory
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        sourcePicker.target = self
        sourcePicker.action = #selector(changeSource)
        sourcePicker.setLocalizedAccessibilityLabel("当前识别来源")
        sourcePicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        openServices.target = self
        openServices.action = #selector(clickOpenServices)

        sourceError.textColor = .systemOrange
        sourceError.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sourceError.isHidden = true

        editShortcut.target = self
        editShortcut.action = #selector(clickEditShortcut)

        modePicker.addLocalizedItem("按一下开始／结束")
        modePicker.addLocalizedItem("按住说话")
        modePicker.selectItem(at: initialMode == .toggle ? 0 : 1)
        modePicker.target = self
        modePicker.action = #selector(changeHotKeyMode)
        modePicker.setLocalizedAccessibilityLabel("快捷键触发")

        let period = TrailingPeriod.load(from: preferences)
        for option in TrailingPeriod.allCases {
            let title: InterfaceText = switch option {
            case .keep: "保留"
            case .singleSentence: "仅单句时移除"
            case .alwaysRemove: "始终移除"
            }
            let item = periodPicker.addLocalizedItem(title)
            item.representedObject = option
            if option == period { periodPicker.select(item) }
        }
        periodPicker.target = self
        periodPicker.action = #selector(changePeriod)
        periodPicker.setLocalizedAccessibilityLabel("末尾句号")

        for language in InterfaceLanguage.allCases {
            languagePicker.addLocalizedItem(language.name).representedObject = language
        }
        languagePicker.selectItem(at: InterfaceLanguage.allCases.firstIndex(of: .load(from: preferences)) ?? 0)
        languagePicker.target = self
        languagePicker.action = #selector(changeLanguage)
        languagePicker.setLocalizedAccessibilityLabel("界面语言")

        glow.state = preferences.object(forKey: ScreenGlow.enabledKey) as? Bool == false ? .off : .on
        glow.target = self
        glow.action = #selector(changeGlow)
        glow.setLocalizedAccessibilityLabel("轻微边缘光效")
        glow.setLocalizedAccessibilityHelp("只在录音开始或结束时显示一次低透明边缘光晕，不会全屏闪烁。系统开启“减少动态效果”时会自动跳过。")

        for toggle in [enableRerecognition, enableCorrection, useDictionary, useMemory] {
            toggle.target = self
            toggle.action = #selector(changeEnhancementToggle(_:))
        }
        enableRewrite.target = self
        enableRewrite.action = #selector(changeRewriteToggle)

        for (button, action, label) in [
            (configureRerecognition, #selector(clickOpenEnhancement), "配置云端 ASR 重识别"),
            (configureCorrection, #selector(clickOpenEnhancement), "配置大模型纠错"),
            (configureRewrite, #selector(clickOpenRewrite), "配置双击改写"),
            (manageDictionary, #selector(clickOpenDictionary), "管理词典"),
            (manageMemory, #selector(clickOpenMemory), "管理 Memory"),
        ] as [(NSButton, Selector, InterfaceText)] {
            button.target = self
            button.action = action
            button.setLocalizedAccessibilityLabel(label)
        }
        for button in [manageDictionary, manageMemory] {
            button.controlSize = .small
        }

        for summary in [rerecognitionSummary, correctionSummary, rewriteSummary] {
            summary.textColor = .secondaryLabelColor
            summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }

        let sourceRow = NSStackView(views: [NSTextField(localizedLabel: "识别来源"), sourcePicker, openServices])
        sourceRow.spacing = 8
        sourceRow.alignment = .firstBaseline

        let shortcutRow = NSStackView(views: [NSTextField(localizedLabel: "听写快捷键"), shortcutLabel, editShortcut])
        shortcutRow.spacing = 10
        shortcutRow.alignment = .firstBaseline

        let modeRow = NSStackView(views: [NSTextField(localizedLabel: "快捷键触发"), modePicker])
        modeRow.spacing = 10
        modeRow.alignment = .firstBaseline

        let periodRow = NSStackView(views: [NSTextField(localizedLabel: "末尾句号"), periodPicker])
        periodRow.spacing = 10
        periodRow.alignment = .firstBaseline

        let languageRow = NSStackView(views: [NSTextField(localizedLabel: "界面语言"), languagePicker])
        languageRow.spacing = 10
        languageRow.alignment = .firstBaseline

        let separator = NSBox()
        separator.boxType = .separator
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let quickHeading = NSTextField(localizedLabel: "功能快捷开关")
        quickHeading.font = .systemFont(ofSize: 13, weight: .semibold)

        let rerecognitionRow = Self.makeToggleRow(toggle: enableRerecognition, action: configureRerecognition)
        let correctionRow = Self.makeToggleRow(toggle: enableCorrection, action: configureCorrection)
        let rewriteRow = Self.makeToggleRow(toggle: enableRewrite, action: configureRewrite)

        let dictionaryCluster = NSStackView(views: [useDictionary, manageDictionary])
        dictionaryCluster.spacing = 6
        dictionaryCluster.alignment = .centerY

        let memoryCluster = NSStackView(views: [useMemory, manageMemory])
        memoryCluster.spacing = 6
        memoryCluster.alignment = .centerY

        let correctionExtras = NSStackView(views: [dictionaryCluster, memoryCluster])
        correctionExtras.spacing = 16
        correctionExtras.alignment = .centerY
        correctionExtras.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)

        let rerecognitionBlock = Self.makeFeatureBlock(row: rerecognitionRow, summary: rerecognitionSummary)
        let correctionBlock = Self.makeFeatureBlock(row: correctionRow, summary: correctionSummary, extra: correctionExtras)
        let rewriteBlock = Self.makeFeatureBlock(row: rewriteRow, summary: rewriteSummary)

        for view in [
            sourceRow, sourceError, shortcutRow, modeRow, periodRow, languageRow, glow,
            separator, quickHeading, rerecognitionBlock, correctionBlock, rewriteBlock,
        ] {
            addArrangedSubview(view)
        }
        setCustomSpacing(6, after: sourceRow)
        setCustomSpacing(16, after: glow)
        setCustomSpacing(10, after: quickHeading)

        NSLayoutConstraint.activate([
            sourceRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            sourceError.widthAnchor.constraint(equalTo: widthAnchor),
            shortcutRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            modeRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            separator.widthAnchor.constraint(equalTo: widthAnchor),
            rerecognitionBlock.widthAnchor.constraint(equalTo: widthAnchor),
            correctionBlock.widthAnchor.constraint(equalTo: widthAnchor),
            rewriteBlock.widthAnchor.constraint(equalTo: widthAnchor),
        ])

        refreshSources()
    }

    required init(coder: NSCoder) { fatalError("GeneralSettingsView is initialized in code.") }

    var selectedMode: Configuration.Mode {
        modePicker.indexOfSelectedItem == 0 ? .toggle : .hold
    }

    func update(
        source: Configuration.Source,
        shortcut: String,
        enhancement: EnhancementSettings,
        rewrite: RewriteSettings,
        rewriteTemplates: [RewriteTemplate],
        rewriteShortcutError: InterfaceText?,
        cloudSources: [Configuration.Source],
        correctionProviders: [CorrectionProvider],
        correctionProfilesError: InterfaceText?,
        editable: Bool
    ) {
        let shouldRefreshSources = activeSource != source || self.cloudSources != cloudSources
        activeSource = source
        self.cloudSources = cloudSources
        self.enhancement = enhancement
        self.rewrite = rewrite

        if shouldRefreshSources { refreshSources() }
        sourcePicker.isEnabled = editable
        openServices.isEnabled = editable

        shortcutLabel.stringValue = HotKey.displayName(shortcut)
        shortcutLabel.setLocalizedAccessibilityLabel("当前快捷键，\(HotKey.displayName(shortcut, spoken: true))")
        editShortcut.isEnabled = editable
        modePicker.isEnabled = editable
        periodPicker.isEnabled = editable

        enableRerecognition.state = enhancement.cloudASREnabled ? .on : .off
        enableRerecognition.isEnabled = editable
        configureRerecognition.isEnabled = editable

        enableCorrection.state = enhancement.correctionEnabled ? .on : .off
        enableCorrection.isEnabled = editable
        configureCorrection.isEnabled = editable

        useDictionary.state = enhancement.dictionaryEnabled ? .on : .off
        useDictionary.isEnabled = editable && enhancement.correctionEnabled
        manageDictionary.isEnabled = editable

        useMemory.state = enhancement.memoryEnabled ? .on : .off
        useMemory.isEnabled = editable && enhancement.correctionEnabled
        manageMemory.isEnabled = editable

        enableRewrite.state = rewrite.enabled ? .on : .off
        enableRewrite.isEnabled = editable
        configureRewrite.isEnabled = editable

        let summary = Self.summaries(
            activeSource: source,
            enhancement: enhancement,
            cloudSources: cloudSources,
            correctionProviders: correctionProviders,
            correctionProfilesError: correctionProfilesError,
            rewrite: rewrite,
            rewriteTemplates: rewriteTemplates,
            rewriteShortcutError: rewriteShortcutError
        )
        rerecognitionSummary.stringValue = summary.rerecognition
        correctionSummary.stringValue = summary.correction
        rewriteSummary.stringValue = summary.rewrite
        rewriteSummary.textColor = summary.rewriteIsWarning ? .systemOrange : .secondaryLabelColor
    }

    func clearErrors() {
        sourceError.setText("")
        sourceError.isHidden = true
    }

    private func refreshSources() {
        sourcePicker.removeAllItems()
        var selectedIndex = 0
        for candidate in Configuration.Source.allCases {
            let needsSetup = candidate != .local && !cloudSources.contains(candidate)
            let title = needsSetup ? "\(candidate.titleText)（待配置）" : candidate.titleText
            sourcePicker.addLocalizedItem(title).representedObject = candidate
            if candidate == activeSource { selectedIndex = sourcePicker.numberOfItems - 1 }
        }
        sourcePicker.selectItem(at: selectedIndex)
    }

    @objc private func changeSource() {
        guard let selected = sourcePicker.selectedItem?.representedObject as? Configuration.Source else { return }
        clearErrors()
        do {
            try onSelectSource(selected)
        } catch {
            sourceError.setText(InterfaceText(error: error))
            sourceError.isHidden = false
            refreshSources()
        }
    }

    @objc private func clickOpenServices() { onOpenServices() }
    @objc private func clickEditShortcut() { onEditShortcut() }
    @objc private func changeHotKeyMode() { onModeChange(selectedMode) }
    @objc private func changePeriod() {
        guard let period = periodPicker.selectedItem?.representedObject as? TrailingPeriod else { return }
        preferences.set(period.rawValue, forKey: TrailingPeriod.key)
    }
    @objc private func changeLanguage() {
        guard let language = languagePicker.selectedItem?.representedObject as? InterfaceLanguage,
              language != InterfaceLanguage.load(from: preferences) else { return }
        language.save(in: preferences)
        onLanguageChange()
    }
    @objc private func changeGlow() { preferences.set(glow.state == .on, forKey: ScreenGlow.enabledKey) }

    @objc private func changeEnhancementToggle(_ sender: NSButton) {
        var next = enhancement
        switch sender {
        case enableRerecognition: next.cloudASREnabled = sender.state == .on
        case enableCorrection: next.correctionEnabled = sender.state == .on
        case useDictionary: next.dictionaryEnabled = sender.state == .on
        case useMemory: next.memoryEnabled = sender.state == .on
        default: return
        }
        onEnhancementChange(next)
    }

    @objc private func changeRewriteToggle() {
        var next = rewrite
        next.enabled = enableRewrite.state == .on
        onRewriteChange(next)
    }

    @objc private func clickOpenEnhancement() { onOpenEnhancement() }
    @objc private func clickOpenRewrite() { onOpenRewrite() }
    @objc private func clickOpenDictionary() { onOpenDictionary() }
    @objc private func clickOpenMemory() { onOpenMemory() }

    private static func makeToggleRow(toggle: NSButton, action: NSButton) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [toggle, spacer, action])
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private static func makeFeatureBlock(
        row: NSStackView, summary: NSTextField, extra: NSView? = nil
    ) -> NSStackView {
        let summaryContainer = NSStackView(views: [summary])
        summaryContainer.orientation = .vertical
        summaryContainer.alignment = .leading
        summaryContainer.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)

        var views: [NSView] = [row, summaryContainer]
        if let extra { views.append(extra) }
        let block = NSStackView(views: views)
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 4
        if let extra { block.setCustomSpacing(6, after: summaryContainer); _ = extra }

        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: block.widthAnchor),
            summaryContainer.widthAnchor.constraint(equalTo: block.widthAnchor),
            summary.widthAnchor.constraint(equalTo: summaryContainer.widthAnchor, constant: -20),
        ])
        return block
    }

    static func summaries(
        activeSource: Configuration.Source,
        enhancement: EnhancementSettings,
        cloudSources: [Configuration.Source],
        correctionProviders: [CorrectionProvider],
        correctionProfilesError: InterfaceText?,
        rewrite: RewriteSettings,
        rewriteTemplates: [RewriteTemplate],
        rewriteShortcutError: InterfaceText?
    ) -> Summary {
        let rerecognitionText: String
        if activeSource != .local {
            rerecognitionText = localized("仅适用于本地听写。")
        } else if let service = enhancement.cloudASRSource, cloudSources.contains(service) {
            rerecognitionText = localized("重识别服务：\(service.title)")
        } else {
            rerecognitionText = localized("待配置。请点击右侧「配置…」选择云端语音识别服务。")
        }

        let correctionText: String
        if let correctionProfilesError {
            correctionText = correctionProfilesError.string
        } else if let id = enhancement.correctionProviderID,
                  let provider = correctionProviders.first(where: { $0.id == id }) {
            correctionText = localized("服务商：\(provider.name)")
        } else {
            correctionText = localized("待配置。请点击右侧「配置…」选择大模型服务商。")
        }

        let rewriteText: String
        let rewriteWarning: Bool
        if let rewriteShortcutError, !rewriteShortcutError.string.isEmpty {
            rewriteText = rewriteShortcutError.string
            rewriteWarning = true
        } else {
            let shortcut = localized("双击 \(HotKey.displayName(rewrite.shortcut))")
            let templateName = rewrite.resolvedTemplate(in: rewriteTemplates)?.displayName.string ?? localized("未选择模板")
            let providerPart: String
            if let correctionProfilesError {
                providerPart = correctionProfilesError.string
            } else if let provider = rewrite.resolvedProvider(
                in: correctionProviders, fallbackID: enhancement.correctionProviderID
            ) {
                providerPart = localized("服务商：\(provider.name)")
            } else {
                providerPart = localized("服务商待配置")
            }
            rewriteText = localized("\(shortcut) · 模板：\(templateName) · \(providerPart)")
            rewriteWarning = false
        }

        return Summary(
            rerecognition: rerecognitionText,
            correction: correctionText,
            rewrite: rewriteText,
            rewriteIsWarning: rewriteWarning
        )
    }

    static func selfCheck() throws {
        guard let defaultTemplate = RewriteTemplate.defaults.first else {
            throw AudioInputError("Default rewrite templates must not be empty.")
        }
        let provider = CorrectionProvider(kind: .deepSeek, name: "DeepSeek", baseURL: CorrectionProvider.Kind.deepSeek.defaultBaseURL, key: "sk-test")
        let configured = summaries(
            activeSource: .local,
            enhancement: EnhancementSettings(cloudASREnabled: true, cloudASRSource: .plan, correctionEnabled: true, correctionProviderID: provider.id),
            cloudSources: [.plan],
            correctionProviders: [provider],
            correctionProfilesError: nil,
            rewrite: RewriteSettings(enabled: true, shortcut: RewriteSettings.defaultHotKey, selectedTemplateID: defaultTemplate.id),
            rewriteTemplates: RewriteTemplate.defaults,
            rewriteShortcutError: nil
        )
        guard configured.rerecognition == "重识别服务：千问 · Token Plan",
              configured.correction == "服务商：DeepSeek",
              !configured.rewriteIsWarning,
              configured.rewrite.contains("服务商：DeepSeek"),
              configured.rewrite.contains(defaultTemplate.name) else {
            throw AudioInputError("General settings configured summaries did not match expected values.")
        }

        let cloudActive = summaries(
            activeSource: .plan,
            enhancement: EnhancementSettings(),
            cloudSources: [.plan],
            correctionProviders: [],
            correctionProfilesError: nil,
            rewrite: RewriteSettings(),
            rewriteTemplates: RewriteTemplate.defaults,
            rewriteShortcutError: "快捷键冲突"
        )
        guard cloudActive.rerecognition == "仅适用于本地听写。",
              cloudActive.correction.hasPrefix("待配置"),
              cloudActive.rewriteIsWarning,
              cloudActive.rewrite == "快捷键冲突" else {
            throw AudioInputError("General settings unconfigured or warning summaries did not match expected values.")
        }

        let language = NSPopUpButton()
        let systemItem = language.addLocalizedItem(InterfaceLanguage.system.name)
        let englishItem = language.addLocalizedItem(InterfaceLanguage.english.name)
        language.select(englishItem)
        let label = NSTextField(localizedLabel: "界面语言")
        let draft = NSTextField(string: "未保存的草稿")
        try InterfaceLanguage.$override.withValue(.english) {
            InterfaceCopy.refresh()
            guard label.stringValue == "Interface Language", systemItem.title == "System Default",
                  language.selectedItem === englishItem, draft.stringValue == "未保存的草稿" else {
                throw AudioInputError("Refreshing English text must keep the existing selection and draft.")
            }
        }
        InterfaceCopy.refresh()
        guard label.stringValue == "界面语言", systemItem.title == "跟随系统", language.selectedItem === englishItem else {
            throw AudioInputError("The existing controls did not return to Chinese.")
        }
    }
}
