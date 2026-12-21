import AppKit

@MainActor
final class RewriteSettingsView: NSStackView, NSTextFieldDelegate, NSTextViewDelegate {
    private let enableRewrite = NSButton(localizedCheckbox: "启用双击改写", target: nil, action: nil)
    private let shortcutLabel = NSTextField(labelWithString: "")
    private let editShortcut = NSButton(localizedTitle: "修改快捷键…", target: nil, action: nil)
    private let shortcutStatus = NSTextField(wrappingLabelWithString: "")
    private let activeTemplate = NSPopUpButton()
    private let providerPicker = NSPopUpButton()
    private let manageProviders = NSButton(localizedTitle: "管理服务商…", target: nil, action: nil)
    private let providerStatus = NSTextField(wrappingLabelWithString: "")
    private let gestureHint = NSTextField(localizedWrappingLabel: "双击改写快捷键时，有选区则改写选中文字，无选区则改写整个输入框。")

    private let templatePicker = NSPopUpButton()
    private let addTemplate = NSButton(localizedTitle: "新建模板", target: nil, action: nil)
    private let removeTemplate = NSButton(localizedTitle: "删除", target: nil, action: nil)
    private let restoreDefaults = NSButton(localizedTitle: "恢复默认", target: nil, action: nil)
    private let templateName = NSTextField()
    private let templatePrompt = NSTextView()
    private let testRewrite = NSButton(localizedTitle: "测试改写", target: nil, action: nil)
    private let saveTemplates = NSButton(localizedTitle: "保存更改", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")

    private let onSettingsChange: (RewriteSettings) -> Void
    private let onEditShortcut: () -> Void
    private let onManageProviders: () -> Void
    private let onSaveTemplates: ([RewriteTemplate]) throws -> [RewriteTemplate]

    private var settings = RewriteSettings()
    private var saved: [RewriteTemplate] = RewriteTemplate.defaults
    private var drafts: [RewriteTemplate] = RewriteTemplate.defaults
    private var editingID: UUID?
    private var templatesError: InterfaceText?
    private var shortcutError: InterfaceText?
    private var providers: [CorrectionProvider] = []
    private var fallbackProviderID: UUID?
    private var providersError: InterfaceText?
    private var editable = true
    private var testTask: Task<Void, Never>?

    init(
        onSettingsChange: @escaping (RewriteSettings) -> Void,
        onEditShortcut: @escaping () -> Void,
        onManageProviders: @escaping () -> Void,
        onSaveTemplates: @escaping ([RewriteTemplate]) throws -> [RewriteTemplate]
    ) {
        self.onSettingsChange = onSettingsChange
        self.onEditShortcut = onEditShortcut
        self.onManageProviders = onManageProviders
        self.onSaveTemplates = onSaveTemplates
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        enableRewrite.target = self
        enableRewrite.action = #selector(changeSettings(_:))
        editShortcut.target = self
        editShortcut.action = #selector(clickEditShortcut)
        activeTemplate.target = self
        activeTemplate.action = #selector(changeSettings(_:))
        activeTemplate.setLocalizedAccessibilityLabel("当前改写模板")
        activeTemplate.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        providerPicker.target = self
        providerPicker.action = #selector(changeSettings(_:))
        providerPicker.setLocalizedAccessibilityLabel("改写服务商")
        providerPicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        manageProviders.target = self
        manageProviders.action = #selector(clickManageProviders)

        shortcutStatus.textColor = .systemOrange
        shortcutStatus.isHidden = true
        providerStatus.textColor = .secondaryLabelColor
        gestureHint.textColor = .secondaryLabelColor

        let shortcutRow = NSStackView(views: [NSTextField(localizedLabel: "改写快捷键"), shortcutLabel, editShortcut])
        shortcutRow.spacing = 10
        shortcutRow.alignment = .firstBaseline

        let activeRow = NSStackView(views: [NSTextField(localizedLabel: "当前模板"), activeTemplate])
        activeRow.spacing = 8
        activeRow.alignment = .firstBaseline

        let providerRow = NSStackView(views: [NSTextField(localizedLabel: "改写服务商"), providerPicker, manageProviders])
        providerRow.spacing = 8
        providerRow.alignment = .firstBaseline

        let separator = NSBox()
        separator.boxType = .separator
        separator.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let templatesHeading = NSTextField(localizedLabel: "模板编辑")
        templatesHeading.font = .systemFont(ofSize: 13, weight: .semibold)

        templatePicker.target = self
        templatePicker.action = #selector(selectEditingTemplate)
        templatePicker.setLocalizedAccessibilityLabel("编辑改写模板")
        templatePicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for (button, action) in [
            (addTemplate, #selector(clickAddTemplate)),
            (removeTemplate, #selector(clickRemoveTemplate)),
            (restoreDefaults, #selector(clickRestoreDefaults)),
            (testRewrite, #selector(clickTestRewrite)),
            (saveTemplates, #selector(clickSaveTemplates)),
        ] {
            button.target = self
            button.action = action
        }
        removeTemplate.setLocalizedAccessibilityLabel("删除当前编辑模板")
        restoreDefaults.setLocalizedAccessibilityHelp("恢复内置默认模板的名称与 Prompt，保留自定义模板。")
        testRewrite.setLocalizedAccessibilityHelp("使用当前草稿 Prompt 和选定服务商发送内置示例进行测试。")

        let toolbar = NSStackView(views: [templatePicker, addTemplate, removeTemplate, restoreDefaults])
        toolbar.spacing = 8
        toolbar.alignment = .firstBaseline

        templateName.delegate = self
        templateName.usesSingleLineMode = true
        templateName.cell?.isScrollable = true
        templateName.isAutomaticTextCompletionEnabled = false
        templateName.setLocalizedAccessibilityLabel("模板名称")
        let nameForm = NSGridView(settingsFields: [("模板名称", templateName)])

        let promptLabel = NSTextField(localizedLabel: "改写 Prompt")
        let promptScroll = NSScrollView()
        promptScroll.documentView = templatePrompt
        promptScroll.borderType = .bezelBorder
        promptScroll.hasVerticalScroller = true
        promptScroll.autohidesScrollers = true
        templatePrompt.delegate = self
        templatePrompt.autoresizingMask = [.width]
        templatePrompt.isVerticallyResizable = true
        templatePrompt.textContainer?.widthTracksTextView = true
        templatePrompt.textContainerInset = NSSize(width: 5, height: 5)
        templatePrompt.font = .systemFont(ofSize: NSFont.systemFontSize)
        templatePrompt.isRichText = false
        templatePrompt.isAutomaticDashSubstitutionEnabled = false
        templatePrompt.isAutomaticQuoteSubstitutionEnabled = false
        templatePrompt.isAutomaticSpellingCorrectionEnabled = false
        templatePrompt.setLocalizedAccessibilityLabel("改写 Prompt")

        let editorActions = NSStackView(views: [testRewrite, saveTemplates])
        editorActions.spacing = 8
        editorActions.alignment = .firstBaseline

        message.textColor = .secondaryLabelColor
        message.isSelectable = true

        for view in [
            enableRewrite, shortcutRow, shortcutStatus, activeRow, providerRow, providerStatus, gestureHint,
            separator, templatesHeading, toolbar, nameForm, promptLabel, promptScroll, editorActions, message,
        ] {
            addArrangedSubview(view)
        }

        NSLayoutConstraint.activate([
            shortcutStatus.widthAnchor.constraint(equalTo: widthAnchor),
            activeRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            providerRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            providerStatus.widthAnchor.constraint(equalTo: widthAnchor),
            gestureHint.widthAnchor.constraint(equalTo: widthAnchor),
            separator.widthAnchor.constraint(equalTo: widthAnchor),
            toolbar.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            templatePicker.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            nameForm.widthAnchor.constraint(equalTo: widthAnchor),
            promptScroll.widthAnchor.constraint(equalTo: widthAnchor),
            promptScroll.heightAnchor.constraint(equalToConstant: 110),
            message.widthAnchor.constraint(equalTo: widthAnchor),
        ])

        refreshAll()
    }

    required init(coder: NSCoder) { fatalError("RewriteSettingsView is initialized in code.") }

    func update(
        settings: RewriteSettings,
        templates: [RewriteTemplate],
        templatesError: InterfaceText?,
        shortcutError: InterfaceText?,
        providers: [CorrectionProvider],
        correctionProviderID: UUID?,
        providersError: InterfaceText?,
        editable: Bool
    ) {
        self.editable = editable
        let providersChanged = self.providers != providers || self.fallbackProviderID != correctionProviderID
            || self.providersError != providersError || self.settings.providerID != settings.providerID
        self.settings = settings
        self.shortcutError = shortcutError
        self.providers = providers
        self.fallbackProviderID = correctionProviderID
        self.providersError = providersError

        let templatesChanged = self.saved != templates || self.templatesError != templatesError
        if templatesChanged {
            cancelTest()
            self.saved = templates
            self.drafts = templates
            if let templatesError { message.setText(templatesError) }
            else if self.templatesError != nil { message.setText("") }
            self.templatesError = templatesError
            refreshTemplates()
        }
        if providersChanged { refreshProviders() }
        refreshTopSettings()
        refreshControls()
    }

    func resetDrafts() {
        cancelTest()
        drafts = saved
        message.setText(templatesError ?? "")
        refreshTemplates()
        refreshControls()
    }

    func cancelTest() {
        guard let testTask else { return }
        testTask.cancel()
        self.testTask = nil
        message.setText("")
        refreshControls()
    }

    func handlesPaste(in fieldEditor: NSText) -> Bool {
        fieldEditor === templateName.currentEditor() || fieldEditor === templatePrompt
    }

    func refreshLanguage() {
        refreshTemplatePickerTitles()
        if templateName.currentEditor() == nil {
            templateName.stringValue = editingIndex.map { drafts[$0].displayName.string } ?? ""
        }
    }

    private var editingIndex: Int? {
        drafts.firstIndex { $0.id == editingID }
    }

    private func syncCurrentDraft() {
        guard let index = editingIndex else { return }
        let name = templateName.currentEditor()?.string ?? templateName.stringValue
        if name != drafts[index].displayName.string { drafts[index].name = name }
        drafts[index].prompt = templatePrompt.string
    }

    func controlTextDidChange(_ notification: Notification) {
        syncCurrentDraft()
        if templatesError == nil { message.setText("") }
        refreshTemplatePickerTitles()
        refreshControls()
    }

    func textDidChange(_ notification: Notification) {
        syncCurrentDraft()
        if templatesError == nil { message.setText("") }
        refreshControls()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)): window?.selectNextKeyView(textView)
        case #selector(NSResponder.insertBacktab(_:)): window?.selectPreviousKeyView(textView)
        default: return false
        }
        return true
    }

    @objc private func changeSettings(_ sender: NSControl) {
        var next = settings
        switch sender {
        case enableRewrite:
            next.enabled = enableRewrite.state == .on
        case activeTemplate:
            if let id = activeTemplate.selectedItem?.representedObject as? UUID {
                next.selectedTemplateID = id
            }
        case providerPicker:
            next.providerID = providerPicker.selectedItem?.representedObject as? UUID
        default:
            return
        }
        onSettingsChange(next)
    }

    @objc private func clickEditShortcut() { onEditShortcut() }

    @objc private func clickManageProviders() { onManageProviders() }

    @objc private func selectEditingTemplate() {
        window?.makeFirstResponder(nil)
        syncCurrentDraft()
        editingID = templatePicker.selectedItem?.representedObject as? UUID
        cancelTest()
        if templatesError == nil { message.setText("") }
        refreshEditorFields()
        refreshControls()
    }

    @objc private func clickAddTemplate() {
        window?.makeFirstResponder(nil)
        syncCurrentDraft()
        cancelTest()
        var title = localized("自定义模板")
        var suffix = 2
        while drafts.contains(where: { $0.name.lowercased() == title.lowercased() }) {
            title = localized("自定义模板 \(suffix)")
            suffix += 1
        }
        let added = RewriteTemplate(name: title, prompt: "", isBuiltIn: false)
        drafts.append(added)
        editingID = added.id
        message.setText("")
        refreshTemplates()
        refreshControls()
        window?.makeFirstResponder(templateName)
    }

    @objc private func clickRemoveTemplate() {
        guard let index = editingIndex, drafts.count > 1 else { return }
        window?.makeFirstResponder(nil)
        cancelTest()
        drafts.remove(at: index)
        editingID = drafts[min(index, drafts.count - 1)].id
        message.setText("点击「保存更改」后生效。")
        refreshTemplates()
        refreshControls()
    }

    @objc private func clickRestoreDefaults() {
        window?.makeFirstResponder(nil)
        syncCurrentDraft()
        cancelTest()
        drafts = RewriteTemplate.restoringDefaults(in: drafts)
        if editingIndex == nil { editingID = drafts.first?.id }
        message.setText("已恢复默认模板，点击「保存更改」后生效。")
        refreshTemplates()
        refreshControls()
    }

    @objc private func clickSaveTemplates() {
        window?.makeFirstResponder(nil)
        syncCurrentDraft()
        do {
            let savedTemplates = try onSaveTemplates(drafts)
            saved = savedTemplates
            drafts = savedTemplates
            if editingIndex == nil { editingID = drafts.first?.id }
            message.setText("已保存改写模板。")
            refreshTemplates()
        } catch {
            message.setText(InterfaceText(error: error))
        }
        refreshControls()
    }

    @objc private func clickTestRewrite() {
        guard testTask == nil else { return }
        window?.makeFirstResponder(nil)
        syncCurrentDraft()
        guard let index = editingIndex else { return }
        let draft = drafts[index]
        guard let provider = settings.resolvedProvider(in: providers, fallbackID: fallbackProviderID) else {
            message.setText("请先在「模型服务」中配置大模型服务商，再于此处或「双击增强」中选择。")
            refreshControls()
            return
        }
        do {
            let client = try CorrectionClient(provider: provider)
            let sample = RewriteTemplate.sampleText(for: draft)
            message.setText("正在用「\(draft.displayName)」测试改写…")
            testTask = Task { [weak self] in
                let start = ContinuousClock.now
                let result: InterfaceText
                do {
                    result = .verbatim(try await client.rewrite(sample, templatePrompt: draft.prompt))
                } catch {
                    result = InterfaceText(error: error)
                }
                guard let self, !Task.isCancelled else { return }
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                self.message.setText("耗时 \(String(format: "%.2f", seconds)) 秒\n\(result)")
                self.testTask = nil
                self.refreshControls()
            }
        } catch {
            message.setText(InterfaceText(error: error))
        }
        refreshControls()
    }

    private func refreshAll() {
        refreshTopSettings()
        refreshProviders()
        refreshTemplates()
        refreshControls()
    }

    private func refreshTopSettings() {
        enableRewrite.state = settings.enabled ? .on : .off
        shortcutLabel.stringValue = localized("双击 \(HotKey.displayName(settings.shortcut))")
        shortcutLabel.setLocalizedAccessibilityLabel("当前改写快捷键，双击 \(HotKey.displayName(settings.shortcut, spoken: true))")
        if let shortcutError, !shortcutError.string.isEmpty {
            shortcutStatus.setText(shortcutError)
            shortcutStatus.isHidden = false
        } else {
            shortcutStatus.setText("")
            shortcutStatus.isHidden = true
        }
        refreshActiveTemplatePicker()
        refreshProviderStatus()
    }

    private func refreshActiveTemplatePicker() {
        activeTemplate.removeAllItems()
        let selected = settings.resolvedTemplate(in: saved)?.id
        var selectedIndex = 0
        for template in saved {
            activeTemplate.addChoice(template.displayName.string, value: template.id)
            if template.id == selected { selectedIndex = activeTemplate.numberOfItems - 1 }
        }
        if activeTemplate.numberOfItems == 0 {
            activeTemplate.addLocalizedItem("暂无模板")
        } else {
            activeTemplate.selectItem(at: selectedIndex)
        }
    }

    private func refreshProviders() {
        providerPicker.removeAllItems()
        let fallbackName = fallbackProviderID.flatMap { id in providers.first { $0.id == id }?.name }
        let inheritTitle: InterfaceText = fallbackName.map { "沿用纠错服务商（\($0)）" } ?? "沿用纠错服务商（待配置）"
        providerPicker.addLocalizedItem(inheritTitle)
        var selectedIndex = 0
        for provider in providers {
            providerPicker.addChoice(provider.name, value: provider.id)
            if provider.id == settings.providerID {
                selectedIndex = providerPicker.numberOfItems - 1
            }
        }
        if let missing = settings.providerID, selectedIndex == 0 {
            providerPicker.addChoice(localized("服务商待配置"), value: missing)
            selectedIndex = providerPicker.numberOfItems - 1
        }
        providerPicker.selectItem(at: selectedIndex)
    }

    func checkMissingProvider() throws {
        let removed = UUID()
        let fallback = CorrectionProvider(kind: .deepSeek, name: "Fixture",
                                          baseURL: CorrectionProvider.Kind.deepSeek.defaultBaseURL, key: "fixture")
        update(settings: RewriteSettings(providerID: removed), templates: RewriteTemplate.defaults,
               templatesError: nil, shortcutError: nil, providers: [fallback], correctionProviderID: fallback.id,
               providersError: nil, editable: true)
        guard providerPicker.selectedItem?.representedObject as? UUID == removed,
              providerPicker.isEnabled, !testRewrite.isEnabled else {
            throw AudioInputError("A removed rewrite provider must remain unconfigured until a new choice is made.")
        }
    }

    private func refreshProviderStatus() {
        if let providersError {
            providerStatus.setText(providersError)
        } else if let provider = settings.resolvedProvider(in: providers, fallbackID: fallbackProviderID),
                  let host = (try? provider.endpoint())?.host {
            providerStatus.setText("输入框内容将发送至\(provider.name)（\(host)）。")
        } else {
            providerStatus.setText("待配置。请在「模型服务」中配置大模型服务商，再于此处或「双击增强」中选择。")
        }
    }

    private func refreshTemplates() {
        if editingIndex == nil {
            editingID = settings.resolvedTemplate(in: drafts)?.id ?? drafts.first?.id
        }
        refreshTemplatePickerTitles()
        refreshActiveTemplatePicker()
        refreshEditorFields()
    }

    private func refreshTemplatePickerTitles() {
        templatePicker.removeAllItems()
        var selectedIndex = 0
        for template in drafts {
            let label = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = label.isEmpty ? localized("未命名模板") : template.displayName.string
            templatePicker.addChoice(title, value: template.id)
            if template.id == editingID { selectedIndex = templatePicker.numberOfItems - 1 }
        }
        if templatePicker.numberOfItems == 0 {
            templatePicker.addLocalizedItem("暂无模板")
        } else {
            templatePicker.selectItem(at: selectedIndex)
        }
    }

    private func refreshEditorFields() {
        let current = editingIndex.map { drafts[$0] }
        templateName.stringValue = current?.displayName.string ?? ""
        templatePrompt.string = current?.prompt ?? ""
    }

    private var hasDefaultChanges: Bool {
        RewriteTemplate.defaults.contains { builtIn in
            drafts.first { $0.id == builtIn.id } != builtIn
        }
    }

    private func refreshControls() {
        let canEdit = editable && templatesError == nil
        let testing = testTask != nil
        enableRewrite.isEnabled = editable
        editShortcut.isEnabled = editable
        activeTemplate.isEnabled = editable && !saved.isEmpty
        providerPicker.isEnabled = editable
        manageProviders.isEnabled = editable

        templatePicker.isEnabled = !drafts.isEmpty && !testing
        addTemplate.isEnabled = canEdit && !testing
        removeTemplate.isEnabled = canEdit && !testing && drafts.count > 1 && editingIndex != nil
        restoreDefaults.isEnabled = canEdit && !testing && hasDefaultChanges
        templateName.isEnabled = canEdit && !testing && editingIndex != nil
        templatePrompt.isEditable = canEdit && !testing && editingIndex != nil
        testRewrite.isEnabled = canEdit && !testing && editingIndex != nil
            && settings.resolvedProvider(in: providers, fallbackID: fallbackProviderID) != nil
        saveTemplates.isEnabled = canEdit && !testing && drafts != saved
        message.isHidden = message.stringValue.isEmpty
    }
}
