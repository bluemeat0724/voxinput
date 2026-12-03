import AppKit

@MainActor
final class DictionarySettingsView: NSStackView, NSTableViewDataSource, NSTableViewDelegate,
                                    NSTextFieldDelegate, NSTextViewDelegate {
    private let table = NSTableView()
    private let list = NSScrollView()
    private let editor = NSStackView()
    private let standard = NSTextField()
    private let misrecognitions = NSTextView()
    private let add = NSButton(title: "添加词条", target: nil, action: nil)
    private let remove = NSButton(title: "删除词条", target: nil, action: nil)
    private let save = NSButton(title: "保存更改", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let onSave: ([DictionaryEntry]) throws -> [DictionaryEntry]
    private var saved: [DictionaryEntry] = []
    private var drafts: [DictionaryEntry] = []
    private var editable = true
    private(set) var loadError: String?
    var hasSavedEntries: Bool { !saved.isEmpty }

    init(onSave: @escaping ([DictionaryEntry]) throws -> [DictionaryEntry]) {
        self.onSave = onSave
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DictionaryEntry")))
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 24
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("词条列表")
        list.documentView = table
        list.borderType = .bezelBorder
        list.hasVerticalScroller = true
        list.autohidesScrollers = true

        standard.delegate = self
        standard.usesSingleLineMode = true
        standard.cell?.isScrollable = true
        standard.isAutomaticTextCompletionEnabled = false
        standard.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        standard.setAccessibilityLabel("标准写法")
        let aliasScroll = NSScrollView()
        aliasScroll.documentView = misrecognitions
        aliasScroll.borderType = .bezelBorder
        aliasScroll.hasVerticalScroller = true
        aliasScroll.autohidesScrollers = true
        misrecognitions.delegate = self
        misrecognitions.autoresizingMask = [.width]
        misrecognitions.isVerticallyResizable = true
        misrecognitions.textContainer?.widthTracksTextView = true
        misrecognitions.textContainerInset = NSSize(width: 5, height: 5)
        misrecognitions.font = .systemFont(ofSize: NSFont.systemFontSize)
        misrecognitions.isRichText = false
        misrecognitions.isAutomaticDashSubstitutionEnabled = false
        misrecognitions.isAutomaticQuoteSubstitutionEnabled = false
        misrecognitions.isAutomaticSpellingCorrectionEnabled = false
        misrecognitions.setAccessibilityLabel("误识词，每行一个，可留空")
        editor.orientation = .vertical
        editor.alignment = .leading
        editor.spacing = 6
        for view in [NSTextField(labelWithString: "标准写法"), standard,
                     NSTextField(labelWithString: "误识词（每行一个，可留空）"), aliasScroll] {
            editor.addArrangedSubview(view)
        }
        editor.setCustomSpacing(12, after: standard)

        for (button, action) in [(add, #selector(addEntry)), (remove, #selector(removeEntry)), (save, #selector(saveEntries))] {
            button.target = self
            button.action = action
        }
        let actions = NSStackView(views: [add, remove])
        actions.spacing = 8
        message.textColor = .secondaryLabelColor
        message.isSelectable = true
        for view in [actions, list, editor, save, message] { addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            list.widthAnchor.constraint(equalTo: widthAnchor),
            list.heightAnchor.constraint(equalToConstant: 112),
            editor.widthAnchor.constraint(equalTo: widthAnchor),
            standard.widthAnchor.constraint(equalTo: editor.widthAnchor),
            aliasScroll.widthAnchor.constraint(equalTo: editor.widthAnchor),
            aliasScroll.heightAnchor.constraint(equalToConstant: 78),
            message.widthAnchor.constraint(equalTo: widthAnchor),
        ])
        showSelection()
    }

    required init(coder: NSCoder) { fatalError("DictionarySettingsView is initialized in code.") }

    func update(entries: [DictionaryEntry], loadError: String?, editable: Bool) {
        self.editable = editable
        if saved != entries || self.loadError != loadError {
            saved = entries
            self.loadError = loadError
            resetDrafts()
        }
        refreshControls()
    }

    func resetDrafts() {
        drafts = saved
        message.stringValue = loadError ?? ""
        reload(selecting: table.selectedRow)
    }

    func handlesPaste(in fieldEditor: NSText) -> Bool {
        fieldEditor === standard.currentEditor() || fieldEditor === misrecognitions
    }

    func numberOfRows(in tableView: NSTableView) -> Int { drafts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let title = drafts[row].standard.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = NSTextField(labelWithString: title.isEmpty ? "新词条" : title)
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showSelection() }

    func controlTextDidChange(_ notification: Notification) { keepDraft() }
    func textDidChange(_ notification: Notification) { keepDraft() }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)): window?.selectNextKeyView(textView)
        case #selector(NSResponder.insertBacktab(_:)): window?.selectPreviousKeyView(textView)
        default: return false
        }
        return true
    }

    @objc private func addEntry() {
        drafts.append(DictionaryEntry(standard: ""))
        message.stringValue = ""
        reload(selecting: drafts.count - 1)
        window?.makeFirstResponder(standard)
    }

    @objc private func removeEntry() {
        let row = table.selectedRow
        guard drafts.indices.contains(row) else { return }
        drafts.remove(at: row)
        message.stringValue = ""
        reload(selecting: row)
    }

    @objc private func saveEntries() {
        window?.makeFirstResponder(nil)
        keepDraft()
        let row = table.selectedRow
        do {
            saved = try onSave(drafts)
            drafts = saved
            reload(selecting: row)
            message.stringValue = "已保存。"
        } catch {
            if let invalid = error as? DictionaryEntry.ValidationError {
                table.selectRowIndexes(IndexSet(integer: invalid.row), byExtendingSelection: false)
                table.scrollRowToVisible(invalid.row)
            }
            message.stringValue = error.localizedDescription
        }
    }

    private func keepDraft() {
        let row = table.selectedRow
        guard drafts.indices.contains(row) else { return }
        let draft = DictionaryEntry(standard: standard.currentEditor()?.string ?? standard.stringValue,
                                    misrecognitions: misrecognitions.string.split(whereSeparator: \.isNewline).map(String.init))
        guard drafts[row] != draft else { return }
        drafts[row] = draft
        table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        message.stringValue = ""
        refreshControls()
    }

    private func reload(selecting row: Int) {
        table.reloadData()
        if !drafts.isEmpty {
            let row = min(max(0, row), drafts.count - 1)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        showSelection()
    }

    private func showSelection() {
        let row = table.selectedRow
        let entry = drafts.indices.contains(row) ? drafts[row] : nil
        standard.stringValue = entry?.standard ?? ""
        misrecognitions.string = entry?.misrecognitions.joined(separator: "\n") ?? ""
        refreshControls()
    }

    private func refreshControls() {
        let canEdit = editable && loadError == nil
        let selected = drafts.indices.contains(table.selectedRow)
        add.isEnabled = canEdit
        remove.isHidden = !selected
        remove.isEnabled = canEdit && selected
        save.isHidden = drafts.isEmpty && saved.isEmpty
        save.isEnabled = canEdit && drafts != saved
        list.isHidden = drafts.isEmpty
        editor.isHidden = !selected
        standard.isEnabled = canEdit && selected
        misrecognitions.isEditable = canEdit && selected
    }
}
