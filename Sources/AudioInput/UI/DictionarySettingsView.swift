import AppKit

@MainActor
final class DictionarySettingsView: NSStackView, NSTableViewDataSource, NSTableViewDelegate,
                                    NSTextFieldDelegate, NSTextViewDelegate {
    private static let standardColumnID = NSUserInterfaceItemIdentifier("DictionaryEntry")
    private static let aliasesColumnID = NSUserInterfaceItemIdentifier("Misrecognitions")
    private static let cellID = NSUserInterfaceItemIdentifier("DictionaryCell")

    private let table = NSTableView()
    private let list = NSScrollView()
    private let add = NSButton(localizedTitle: "添加词条…", target: nil, action: nil)
    private let edit = NSButton(localizedTitle: "编辑词条…", target: nil, action: nil)
    private let remove = NSButton(localizedTitle: "删除词条…", target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 326),
                                styleMask: [.titled], backing: .buffered, defer: true)
    private let editorTitle = NSTextField(labelWithString: "")
    private let standard = NSTextField()
    private let misrecognitions = NSTextView()
    private let save = NSButton(localizedTitle: "保存词条", target: nil, action: nil)
    private let editMessage = NSTextField(wrappingLabelWithString: "")
    private let onSave: ([DictionaryEntry]) throws -> [DictionaryEntry]
    private var entries: [DictionaryEntry] = []
    private var original: DictionaryEntry?
    private var deletionError: InterfaceText?
    private var editable = true
    private(set) var loadError: InterfaceText?
    var hasSavedEntries: Bool { !entries.isEmpty }
    private var canEdit: Bool { editable && loadError == nil }
    private var selectedEntry: DictionaryEntry? {
        entries.indices.contains(table.selectedRow) ? entries[table.selectedRow] : nil
    }
    private var editedEntry: DictionaryEntry {
        DictionaryEntry(standard: standard.currentEditor()?.string ?? standard.stringValue,
                        misrecognitions: misrecognitions.string.split(whereSeparator: \.isNewline).map(String.init))
    }

    init(onSave: @escaping ([DictionaryEntry]) throws -> [DictionaryEntry]) {
        self.onSave = onSave
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        let terms = NSTableColumn(identifier: Self.standardColumnID)
        InterfaceCopy.set(terms, "title", "标准写法") { $0.title = $1 }
        terms.width = 160
        terms.resizingMask = []
        let aliases = NSTableColumn(identifier: Self.aliasesColumnID)
        InterfaceCopy.set(aliases, "title", "误识词") { $0.title = $1 }
        table.addTableColumn(terms)
        table.addTableColumn(aliases)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .inset
        table.rowHeight = 24
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(editEntry(_:))
        table.setLocalizedAccessibilityLabel("词条列表")
        list.documentView = table
        list.borderType = .bezelBorder
        list.hasVerticalScroller = true
        list.autohidesScrollers = true

        for (button, action) in [(add, #selector(addEntry)), (edit, #selector(editEntry(_:))),
                                 (remove, #selector(removeEntry)), (save, #selector(saveEntry))] {
            button.target = self
            button.action = action
        }
        let actions = NSStackView(views: [add, edit, remove])
        actions.spacing = 8
        message.textColor = .secondaryLabelColor
        message.isSelectable = true
        for view in [actions, list, message] { addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            list.widthAnchor.constraint(equalTo: widthAnchor),
            list.heightAnchor.constraint(equalToConstant: 180),
            message.widthAnchor.constraint(equalTo: widthAnchor),
        ])

        standard.delegate = self
        standard.usesSingleLineMode = true
        standard.cell?.isScrollable = true
        standard.isAutomaticTextCompletionEnabled = false
        standard.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        standard.setLocalizedAccessibilityLabel("标准写法")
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
        misrecognitions.setLocalizedAccessibilityLabel("误识词，每行一个，可留空")
        editorTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        editMessage.textColor = .secondaryLabelColor
        let editor = NSStackView(views: [editorTitle, NSTextField(localizedLabel: "标准写法"), standard,
                                         NSTextField(localizedLabel: "误识词（每行一个，可留空）"), aliasScroll, editMessage])
        editor.orientation = .vertical
        editor.alignment = .leading
        editor.spacing = 6
        editor.setCustomSpacing(12, after: editorTitle)
        editor.setCustomSpacing(12, after: standard)
        let cancel = NSButton(localizedTitle: "取消", target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        save.keyEquivalent = "\r"
        save.keyEquivalentModifierMask = .command
        let editorActions = NSStackView(views: [cancel, save])
        editorActions.spacing = 8
        editorActions.setHuggingPriority(.required, for: .horizontal)
        let content = NSView()
        sheet.contentView = content
        for view in [editor, editorActions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            editor.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            editor.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            standard.widthAnchor.constraint(equalTo: editor.widthAnchor),
            aliasScroll.widthAnchor.constraint(equalTo: editor.widthAnchor),
            aliasScroll.heightAnchor.constraint(equalToConstant: 78),
            editMessage.widthAnchor.constraint(equalTo: editor.widthAnchor),
            editorActions.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            editorActions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            editorActions.topAnchor.constraint(greaterThanOrEqualTo: editor.bottomAnchor, constant: 8),
        ])
        sheet.autorecalculatesKeyViewLoop = false
        standard.nextKeyView = misrecognitions
        misrecognitions.nextKeyView = cancel
        cancel.nextKeyView = save
        save.nextKeyView = standard
        sheet.initialFirstResponder = standard
        refreshControls()
    }

    required init(coder: NSCoder) { fatalError("DictionarySettingsView is initialized in code.") }

    func update(entries: [DictionaryEntry], loadError: InterfaceText?, editable: Bool) {
        self.editable = editable
        if self.loadError != loadError { editMessage.setText(loadError ?? "") }
        if self.entries != entries || self.loadError != loadError { deletionError = nil }
        self.loadError = loadError
        if self.entries != entries {
            let row = selectedEntry.flatMap { entries.firstIndex(of: $0) } ?? table.selectedRow
            showEntries(entries, selecting: row)
        } else {
            refreshControls()
        }
    }

    func handlesPaste(in fieldEditor: NSText) -> Bool {
        fieldEditor === standard.currentEditor() || fieldEditor === misrecognitions
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        let text = tableColumn?.identifier == Self.standardColumnID
            ? entry.standard : entry.misrecognitions.joined(separator: "、")
        if let cell = tableView.makeView(withIdentifier: Self.cellID, owner: self) as? NSTableCellView {
            cell.textField?.stringValue = text
            cell.toolTip = text
            return cell
        }
        let label = NSTextField(labelWithString: text)
        label.usesSingleLineMode = true
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.identifier = Self.cellID
        cell.toolTip = text
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 1),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { refreshControls() }

    func controlTextDidChange(_ notification: Notification) {
        editMessage.setText("")
        refreshEditor()
    }

    func textDidChange(_ notification: Notification) { controlTextDidChange(notification) }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)): sheet.selectNextKeyView(textView)
        case #selector(NSResponder.insertBacktab(_:)): sheet.selectPreviousKeyView(textView)
        default: return false
        }
        return true
    }

    @objc private func addEntry() { openEditor(for: nil) }

    @objc private func editEntry(_ sender: Any?) {
        guard !(sender is NSTableView) || table.clickedRow >= 0, let selectedEntry else { return }
        openEditor(for: selectedEntry)
    }

    private func openEditor(for entry: DictionaryEntry?) {
        guard canEdit, let window, window.sheets.isEmpty, sheet.sheetParent == nil else { return }
        original = entry
        standard.stringValue = entry?.standard ?? ""
        misrecognitions.string = entry?.misrecognitions.joined(separator: "\n") ?? ""
        editMessage.setText("")
        let title: InterfaceText = entry == nil ? "添加词条" : "编辑词条"
        InterfaceCopy.set(sheet, "title", title) { $0.title = $1 }
        editorTitle.setText(title)
        refreshEditor()
        window.beginSheet(sheet)
        sheet.makeFirstResponder(standard)
    }

    @objc func cancelEditing() {
        guard let parent = sheet.sheetParent else { return }
        sheet.makeFirstResponder(nil)
        parent.endSheet(sheet)
        original = nil
        standard.stringValue = ""
        misrecognitions.string = ""
    }

    @objc private func saveEntry() {
        guard save.isEnabled, sheet.sheetParent != nil,
              (sheet.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        let entry = editedEntry
        var updated = entries
        let row: Int
        if let original {
            guard let index = entries.firstIndex(of: original) else {
                editMessage.setText("这条词条已变更。请取消后重新打开。")
                refreshEditor()
                return
            }
            row = index
            updated[row] = entry
        } else {
            row = updated.count
            updated.append(entry)
        }

        do {
            try commit(updated, selecting: row)
            cancelEditing()
        } catch {
            editMessage.setText(InterfaceText(error: error))
            refreshEditor()
        }
    }

    @objc private func removeEntry() {
        guard canEdit, let window, window.sheets.isEmpty, let entry = selectedEntry else { return }
        let alert = NSAlert()
        alert.messageText = localized("删除词条？")
        let term = entry.standard.prefix(48)
        alert.informativeText = localized("「\(term)\(term.endIndex == entry.standard.endIndex ? "" : "…")」将从词典中移除。")
        let cancel = alert.addButton(withTitle: localized("取消"))
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        alert.addButton(withTitle: localized("删除")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            do {
                guard self.canEdit else {
                    throw AudioInputError(self.loadError ?? "请等当前听写结束后再删除词条。")
                }
                guard let row = self.entries.firstIndex(of: entry) else {
                    throw AudioInputError("这条词条已变更。请重新选择。")
                }
                var updated = self.entries
                updated.remove(at: row)
                try self.commit(updated, selecting: row)
            } catch {
                self.deletionError = InterfaceText(error: error)
                self.refreshControls()
            }
        }
    }

    private func commit(_ updated: [DictionaryEntry], selecting row: Int) throws {
        let saved = try onSave(updated)
        deletionError = nil
        showEntries(saved, selecting: row)
    }

    private func showEntries(_ saved: [DictionaryEntry], selecting row: Int) {
        if entries != saved {
            entries = saved
            table.reloadData()
        }
        if !entries.isEmpty {
            let row = min(max(0, row), entries.count - 1)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        refreshControls()
    }

    private func refreshControls() {
        let hasSelection = selectedEntry != nil
        add.isEnabled = canEdit
        edit.isEnabled = canEdit && hasSelection
        remove.isEnabled = edit.isEnabled
        list.isHidden = entries.isEmpty
        message.setText(loadError ?? deletionError
            ?? (entries.isEmpty ? "还没有词条。可以添加常被听错的人名或术语。" : ""))
        message.isHidden = message.stringValue.isEmpty
        refreshEditor()
    }

    private func refreshEditor() {
        standard.isEnabled = canEdit
        misrecognitions.isEditable = canEdit
        let entry = editedEntry
        save.isEnabled = canEdit && entry != original && !entry.standard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        editMessage.isHidden = editMessage.stringValue.isEmpty
    }

    static func selfCheck() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("dictionary.json")
        weak var presented: DictionarySettingsView?
        let view = DictionarySettingsView {
            let saved = try DictionaryEntry.save($0, to: file)
            presented?.update(entries: saved, loadError: nil, editable: true)
            return saved
        }
        presented = view
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 320), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer {
            view.cancelEditing()
            window.close()
        }

        func typeStandard(_ value: String) {
            if let editor = view.standard.currentEditor() { editor.string = value }
            else { view.standard.stringValue = value }
            view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.standard))
        }

        view.add.performClick(nil)
        view.standard.currentEditor()?.doCommand(by: #selector(NSResponder.insertTab(_:)))
        guard view.sheet.firstResponder === view.misrecognitions,
              view.textView(view.misrecognitions, doCommandBy: #selector(NSResponder.insertBacktab(_:))),
              view.standard.currentEditor() != nil else {
            throw AudioInputError("Dictionary keyboard focus must move between the spelling and aliases.")
        }
        typeStandard("临时词条")
        view.cancelEditing()
        guard view.entries.isEmpty, !FileManager.default.fileExists(atPath: file.path) else {
            throw AudioInputError("Cancelling a dictionary draft must leave the list and disk unchanged.")
        }

        let first = DictionaryEntry(standard: "OpenAI")
        view.add.performClick(nil)
        typeStandard(first.standard)
        view.save.performClick(nil)
        guard view.entries == [first], try DictionaryEntry.load(from: file) == [first] else {
            throw AudioInputError("Saving a dictionary term must update the list and disk immediately.")
        }

        view.add.performClick(nil)
        typeStandard("openai")
        view.misrecognitions.string = "斯威夫特"
        view.save.performClick(nil)
        guard view.sheet.sheetParent === window, !view.editMessage.isHidden,
              view.editedEntry == .init(standard: "openai", misrecognitions: ["斯威夫特"]),
              try DictionaryEntry.load(from: file) == [first] else {
            throw AudioInputError("A conflicting term must keep the editor open and preserve the saved dictionary.")
        }
        typeStandard("Swift")
        view.save.performClick(nil)
        let expected = [first, DictionaryEntry(standard: "Swift", misrecognitions: ["斯威夫特"])]
        guard view.entries == expected, view.table.selectedRow == 1, view.sheet.sheetParent == nil,
              try DictionaryEntry.load(from: file) == expected else {
            throw AudioInputError("Correcting a rejected term must preserve its aliases and select the saved row.")
        }
        print("Dictionary AppKit check passed.")
    }
}
