import AppKit

@MainActor
final class CorrectionSettingsView: NSStackView, NSTextViewDelegate {
    private let provider = NSPopUpButton()
    private let add = NSPopUpButton(frame: .zero, pullsDown: true)
    private let remove = NSButton(title: "移除", target: nil, action: nil)
    private let name = NSTextField()
    private let base = NSTextField()
    private let key = NSSecureTextField()
    private let models = NSTextView()
    private let testModel = NSPopUpButton()
    private let policy = NSButton(title: "Token Plan 使用规范", target: nil, action: nil)
    private let test = NSButton(title: "测试纠错", target: nil, action: nil)
    private let save = NSButton(title: "保存更改", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let editor = NSStackView()
    private let onSave: ([CorrectionProvider]) throws -> Void
    private var saved: [CorrectionProvider] = []
    private var drafts: [CorrectionProvider] = []
    private var selection: UUID?
    private var loadError: String?
    private var editable = true
    private var testTask: Task<Void, Never>?

    init(onSave: @escaping ([CorrectionProvider]) throws -> Void) {
        self.onSave = onSave
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        provider.target = self
        provider.action = #selector(selectProvider)
        provider.setAccessibilityLabel("纠错服务商")
        provider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add.addItem(withTitle: "添加服务商…")
        for kind in CorrectionProvider.Kind.allCases {
            let item = NSMenuItem(title: kind.title, action: #selector(addProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind.rawValue
            add.menu?.addItem(item)
        }
        remove.setAccessibilityLabel("移除当前纠错服务商")
        policy.bezelStyle = .inline
        for (button, action) in [(remove, #selector(removeProvider)), (policy, #selector(openPolicy)),
                                 (test, #selector(testCorrection)), (save, #selector(saveChanges))] {
            button.target = self
            button.action = action
        }
        let providerRow = NSStackView(views: [provider, add, remove])
        providerRow.spacing = 8

        let names = ["服务商名称", "Base URL", "API Key"]
        let fields: [NSTextField] = [name, base, key]
        for (title, field) in zip(names, fields) {
            field.setAccessibilityLabel(title)
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.isAutomaticTextCompletionEnabled = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        base.placeholderString = "https://example.com/v1"
        let labels = names.map(NSTextField.init(labelWithString:))
        let form = NSGridView(views: zip(labels, fields).map { [$0.0, $0.1] })
        form.columnSpacing = 12
        form.rowSpacing = 10
        form.column(at: 0).xPlacement = .trailing
        form.column(at: 1).xPlacement = .fill

        let modelScroll = NSScrollView()
        modelScroll.borderType = .bezelBorder
        modelScroll.hasVerticalScroller = true
        modelScroll.autohidesScrollers = true
        modelScroll.documentView = models
        models.autoresizingMask = [.width]
        models.isVerticallyResizable = true
        models.textContainer?.widthTracksTextView = true
        models.textContainerInset = NSSize(width: 5, height: 5)
        models.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        models.isRichText = false
        models.isAutomaticDashSubstitutionEnabled = false
        models.isAutomaticQuoteSubstitutionEnabled = false
        models.isAutomaticSpellingCorrectionEnabled = false
        models.setAccessibilityLabel("模型 ID，每行一个")
        models.delegate = self
        testModel.setAccessibilityLabel("测试纠错使用的模型")
        testModel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [testModel, test, save])
        actions.spacing = 8
        test.setAccessibilityHelp("发送一段内置示例，检查当前配置和模型。")
        test.toolTip = "发送内置示例文本。"

        editor.orientation = .vertical
        editor.alignment = .leading
        editor.spacing = 10
        for control in [form, policy, NSTextField(labelWithString: "模型 ID（每行一个）"), modelScroll] {
            editor.addArrangedSubview(control)
        }
        message.textColor = .secondaryLabelColor
        message.isSelectable = true
        for control in [providerRow, editor, actions, message] { addArrangedSubview(control) }
        NSLayoutConstraint.activate([
            providerRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            editor.widthAnchor.constraint(equalTo: widthAnchor),
            form.widthAnchor.constraint(equalTo: editor.widthAnchor),
            modelScroll.heightAnchor.constraint(equalToConstant: 82),
            modelScroll.widthAnchor.constraint(equalTo: editor.widthAnchor),
            actions.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            message.widthAnchor.constraint(equalTo: widthAnchor),
        ])
        refreshProviders()
    }

    required init(coder: NSCoder) { fatalError("CorrectionSettingsView is initialized in code.") }

    func update(providers: [CorrectionProvider], loadError: String?, editable: Bool) {
        self.editable = editable
        if saved != providers || self.loadError != loadError {
            cancelTest()
            saved = providers
            drafts = providers
            self.loadError = loadError
            message.stringValue = loadError ?? ""
            refreshProviders()
        }
        refreshControls()
    }

    func resetDrafts() {
        cancelTest()
        drafts = saved
        message.stringValue = loadError ?? ""
        refreshProviders()
    }

    func cancelTest() {
        guard let testTask else { return }
        testTask.cancel()
        self.testTask = nil
        message.stringValue = ""
        refreshControls()
    }

    func handlesPaste(in fieldEditor: NSText) -> Bool {
        fieldEditor === models || [name, base, key].contains { fieldEditor === $0.currentEditor() }
    }

    private var selectedIndex: Int? { drafts.firstIndex { $0.id == selection } }
    private var modelIDs: [String] {
        models.string.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func keepDraft() {
        guard let selectedIndex else { return }
        window?.makeFirstResponder(nil)
        drafts[selectedIndex].name = name.stringValue
        drafts[selectedIndex].baseURL = base.stringValue
        drafts[selectedIndex].key = key.stringValue
        drafts[selectedIndex].models = modelIDs
    }

    @objc private func selectProvider() {
        keepDraft()
        selection = provider.selectedItem?.representedObject as? UUID
        cancelTest()
        message.stringValue = ""
        refreshProviders()
    }

    @objc private func addProvider(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let kind = CorrectionProvider.Kind(rawValue: raw) else { return }
        keepDraft()
        cancelTest()
        let added = CorrectionProvider(kind: kind, name: kind == .custom ? "" : kind.title, baseURL: kind.defaultBaseURL)
        drafts.append(added)
        selection = added.id
        message.stringValue = ""
        refreshProviders()
        window?.makeFirstResponder(name)
    }

    @objc private func removeProvider() {
        guard let selectedIndex else { return }
        cancelTest()
        drafts.remove(at: selectedIndex)
        message.stringValue = "保存后移除该服务商。"
        refreshProviders()
    }

    @objc private func saveChanges() {
        keepDraft()
        do {
            try onSave(drafts)
            message.stringValue = "已保存。"
        } catch {
            message.stringValue = error.localizedDescription
        }
        refreshControls()
    }

    @objc private func openPolicy() {
        if let url = URL(string: "https://platform.qianwenai.com/docs/token-plan/token-plan-permissions-and-usage") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func testCorrection() {
        keepDraft()
        guard let selectedIndex, let model = testModel.selectedItem?.title else { return }
        do {
            let client = try CorrectionClient(provider: drafts[selectedIndex], model: model)
            message.stringValue = "正在测试 \(model)…"
            testTask = Task { [weak self] in
                let start = ContinuousClock.now
                let result: String
                do { result = try await client.correct(CorrectionClient.sample) }
                catch { result = error.localizedDescription }
                guard let self, !Task.isCancelled else { return }
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                self.message.stringValue = "耗时 \(String(format: "%.2f", seconds)) 秒\n\(result)"
                self.testTask = nil
                self.refreshControls()
            }
        } catch {
            message.stringValue = error.localizedDescription
        }
        refreshControls()
    }

    func textDidChange(_ notification: Notification) { refreshTestModels() }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)): window?.selectNextKeyView(textView)
        case #selector(NSResponder.insertBacktab(_:)): window?.selectPreviousKeyView(textView)
        default: return false
        }
        return true
    }

    private func refreshTestModels() {
        let current = testModel.selectedItem?.title
        testModel.removeAllItems()
        testModel.addItems(withTitles: modelIDs)
        if let current { testModel.selectItem(withTitle: current) }
        if testModel.indexOfSelectedItem == -1, testModel.numberOfItems > 0 { testModel.selectItem(at: 0) }
        refreshControls()
    }

    private func refreshProviders() {
        if selectedIndex == nil { selection = drafts.first?.id }
        provider.removeAllItems()
        for draft in drafts {
            provider.addChoice(draft.name.isEmpty ? "未命名服务商" : draft.name, value: draft.id)
        }
        if let selectedIndex { provider.selectItem(at: selectedIndex) }
        else { provider.addItem(withTitle: "暂无服务商") }
        let selected = selectedIndex.map { drafts[$0] }
        name.stringValue = selected?.name ?? ""
        base.stringValue = selected?.baseURL ?? ""
        key.stringValue = selected?.key ?? ""
        models.string = selected?.models.joined(separator: "\n") ?? ""
        policy.isHidden = selected?.kind != .tokenPlan
        refreshTestModels()
    }

    private func refreshControls() {
        let canEdit = editable && loadError == nil
        let testing = testTask != nil
        editor.isHidden = selection == nil
        provider.isEnabled = !drafts.isEmpty
        add.isEnabled = canEdit
        remove.isEnabled = canEdit && selection != nil
        name.isEnabled = canEdit && !testing
        base.isEnabled = name.isEnabled
        base.isEditable = selectedIndex.map { drafts[$0].kind != .deepSeek } ?? false
        key.isEnabled = name.isEnabled
        models.isEditable = canEdit && !testing
        testModel.isEnabled = canEdit && !testing && testModel.numberOfItems > 0
        test.isEnabled = testModel.isEnabled
        testModel.isHidden = selection == nil
        test.isHidden = selection == nil
        save.isEnabled = canEdit && !testing && (selection != nil || drafts != saved)
        save.isHidden = drafts.isEmpty && saved.isEmpty
        message.isHidden = message.stringValue.isEmpty
    }
}

extension NSPopUpButton {
    func addChoice(_ caption: String, value: Any) {
        var title = caption
        var number = 2
        while item(withTitle: title) != nil {
            title = "\(caption) (\(number))"
            number += 1
        }
        addItem(withTitle: title)
        lastItem?.representedObject = value
    }
}
