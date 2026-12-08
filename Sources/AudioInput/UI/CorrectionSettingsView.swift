import AppKit

@MainActor
final class CorrectionSettingsView: NSStackView {
    private let provider = NSPopUpButton()
    private let add = NSPopUpButton(frame: .zero, pullsDown: true)
    private let remove = NSButton(localizedTitle: "移除", target: nil, action: nil)
    private let name = NSTextField()
    private let base = NSTextField()
    private let key = NSSecureTextField()
    private let model = NSTextField(wrappingLabelWithString: "")
    private let thinking = NSTextField(labelWithString: "")
    private let policy = NSButton(localizedTitle: "Token Plan 使用规范", target: nil, action: nil)
    private let test = NSButton(localizedTitle: "测试模型", target: nil, action: nil)
    private let save = NSButton(localizedTitle: "保存更改", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let editor = NSStackView()
    private let onSave: ([CorrectionProvider]) throws -> Void
    private var saved: [CorrectionProvider] = []
    private var drafts: [CorrectionProvider] = []
    private var selection: UUID?
    private var loadError: InterfaceText?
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
        provider.setLocalizedAccessibilityLabel("大模型服务商")
        add.addLocalizedItem("添加服务商…")
        for kind in CorrectionProvider.Kind.supported {
            let item = NSMenuItem(localizedTitle: kind.titleText, action: #selector(addProvider(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = kind
            add.menu?.addItem(item)
        }
        remove.setLocalizedAccessibilityLabel("移除当前大模型服务商")
        policy.bezelStyle = .inline
        for (button, action) in [(remove, #selector(removeProvider)), (policy, #selector(openPolicy)),
                                 (test, #selector(testCorrection)), (save, #selector(saveChanges))] {
            button.target = self
            button.action = action
        }
        let providerRow = NSStackView(views: [provider, add, remove])
        providerRow.spacing = 8
        providerRow.alignment = .firstBaseline

        base.placeholderString = "https://example.com/v1"
        let form = NSGridView(settingsFields: [("服务商名称", name), ("Base URL", base), ("API Key", key)])
        provider.cell?.lineBreakMode = .byTruncatingTail
        provider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        thinking.textColor = .secondaryLabelColor

        let actions = NSStackView(views: [test, save, policy])
        actions.spacing = 8
        actions.alignment = .firstBaseline
        test.setLocalizedAccessibilityHelp("发送一段内置示例，检查当前配置和模型连通性。")
        InterfaceCopy.set(test, "toolTip", "发送内置示例文本测试模型。") { $0.toolTip = $1 }

        editor.orientation = .vertical
        editor.alignment = .leading
        editor.spacing = 10
        for control in [form, model, thinking] {
            editor.addArrangedSubview(control)
        }
        message.textColor = .secondaryLabelColor
        message.isSelectable = true
        for control in [providerRow, editor, actions, message] { addArrangedSubview(control) }
        NSLayoutConstraint.activate([
            providerRow.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            provider.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            editor.widthAnchor.constraint(equalTo: widthAnchor),
            form.widthAnchor.constraint(equalTo: editor.widthAnchor),
            model.widthAnchor.constraint(equalTo: editor.widthAnchor),
            actions.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            message.widthAnchor.constraint(equalTo: widthAnchor),
        ])
        refreshProviders()
    }

    required init(coder: NSCoder) { fatalError("CorrectionSettingsView is initialized in code.") }

    func update(providers: [CorrectionProvider], loadError: InterfaceText?, editable: Bool) {
        self.editable = editable
        if saved != providers || self.loadError != loadError {
            cancelTest()
            saved = providers
            drafts = providers
            self.loadError = loadError
            message.setText(loadError ?? "")
            refreshProviders()
        } else {
            refreshControls()
        }
    }

    func resetDrafts() {
        cancelTest()
        drafts = saved
        message.setText(loadError ?? "")
        refreshProviders()
    }

    func clearFields() {
        cancelTest()
        drafts = saved
        name.stringValue = ""
        base.stringValue = ""
        key.stringValue = ""
        message.setText("")
    }

    func cancelTest() {
        guard let testTask else { return }
        testTask.cancel()
        self.testTask = nil
        message.setText("")
        refreshControls()
    }

    func handlesPaste(in fieldEditor: NSText) -> Bool {
        [name, base, key].contains { fieldEditor === $0.currentEditor() }
    }

    private var selectedIndex: Int? { drafts.firstIndex { $0.id == selection } }
    private func keepDraft() {
        guard let selectedIndex else { return }
        window?.makeFirstResponder(nil)
        drafts[selectedIndex].name = name.stringValue
        drafts[selectedIndex].baseURL = base.stringValue
        drafts[selectedIndex].key = key.stringValue
    }

    @objc private func selectProvider() {
        keepDraft()
        selection = provider.selectedItem?.representedObject as? UUID
        cancelTest()
        message.setText("")
        refreshProviders()
    }

    @objc private func addProvider(_ item: NSMenuItem) {
        guard let kind = item.representedObject as? CorrectionProvider.Kind else { return }
        keepDraft()
        cancelTest()
        let added = CorrectionProvider(kind: kind, name: kind.title, baseURL: kind.defaultBaseURL)
        drafts.append(added)
        selection = added.id
        message.setText("")
        refreshProviders()
        window?.makeFirstResponder(name)
    }

    @objc private func removeProvider() {
        guard let selectedIndex else { return }
        cancelTest()
        drafts.remove(at: selectedIndex)
        message.setText("保存后移除该服务商。")
        refreshProviders()
    }

    @objc private func saveChanges() {
        keepDraft()
        do {
            try onSave(drafts)
            message.setText("已保存。")
        } catch {
            message.setText(InterfaceText(error: error))
        }
        refreshControls()
    }

    @objc private func openPolicy() {
        if let url = URL(string: "https://platform.qianwenai.com/docs/token-plan/token-plan-permissions-and-usage") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func testCorrection() {
        guard testTask == nil else { return }
        keepDraft()
        guard let selectedIndex else { return }
        do {
            let draft = drafts[selectedIndex]
            let client = try CorrectionClient(provider: draft)
            message.setText("正在测试 \(try draft.preset.name)…")
            testTask = Task { [weak self] in
                let start = ContinuousClock.now
                let result: InterfaceText
                do { result = .verbatim(try await client.correct(CorrectionClient.sample)) }
                catch { result = InterfaceText(error: error) }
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

    private func refreshProviders() {
        if selectedIndex == nil { selection = drafts.first?.id }
        provider.removeAllItems()
        for draft in drafts {
            if draft.name.isEmpty {
                provider.addLocalizedItem("未命名服务商").representedObject = draft.id
            } else {
                provider.addChoice(draft.name, value: draft.id)
            }
        }
        if let selectedIndex { provider.selectItem(at: selectedIndex) }
        else { provider.addLocalizedItem("暂无服务商") }
        let selected = selectedIndex.map { drafts[$0] }
        name.stringValue = selected?.name ?? ""
        base.stringValue = selected?.baseURL ?? ""
        key.stringValue = selected?.key ?? ""
        let preset = try? selected?.preset
        model.setText(preset.map { "模型  \($0.name)" } ?? "")
        model.toolTip = preset?.id
        thinking.setText(preset.map { "思考  \($0.thinking.titleText)" } ?? "")
        policy.isHidden = selected?.kind != .tokenPlan
        refreshControls()
    }

    private func refreshControls() {
        let canEdit = editable && loadError == nil
        let testing = testTask != nil
        let draft = selectedIndex.map { drafts[$0] }
        editor.isHidden = selection == nil
        provider.isEnabled = !drafts.isEmpty
        provider.toolTip = draft?.name
        add.isEnabled = canEdit
        remove.isEnabled = canEdit && selection != nil
        name.isEnabled = canEdit && !testing
        base.isEnabled = name.isEnabled
        base.isEditable = draft.map { $0.kind != .deepSeek && $0.kind != .gemini } ?? false
        base.toolTip = base.isEditable ? nil : draft?.baseURL
        key.isEnabled = name.isEnabled
        test.isEnabled = canEdit && !testing && draft != nil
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
