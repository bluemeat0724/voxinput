import AppKit

@MainActor
final class MemorySettingsView: NSStackView, NSTextViewDelegate {
    private let editor = NSTextView()
    private let save = NSButton(localizedTitle: "保存更改", target: nil, action: nil)
    private let capacity = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let onSave: (String) throws -> String
    private var saved = ""
    private var draft = ""
    private var editable = true
    private(set) var loadError: InterfaceText?
    var hasSavedContent: Bool { CorrectionMemory.hasContent(saved) }

    init(onSave: @escaping (String) throws -> String) {
        self.onSave = onSave
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12

        let hint = NSTextField(localizedWrappingLabel: "项目背景、缩写和写法偏好。留空保存可清空，启用后随转写发送。")
        hint.textColor = .secondaryLabelColor
        let scroll = NSScrollView()
        scroll.documentView = editor
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        editor.delegate = self
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 5, height: 5)
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.isRichText = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.setLocalizedAccessibilityLabel("Memory 内容")
        editor.setLocalizedAccessibilityHelp("保存后，大模型纠错会使用这份项目背景和写法偏好。")
        save.target = self
        save.action = #selector(saveContent)
        capacity.textColor = .secondaryLabelColor
        capacity.setLocalizedAccessibilityLabel("Memory 剩余容量")
        message.textColor = .secondaryLabelColor
        message.isSelectable = true
        for view in [hint, scroll, capacity, save, message] { addArrangedSubview(view) }
        NSLayoutConstraint.activate([
            hint.widthAnchor.constraint(equalTo: widthAnchor),
            scroll.widthAnchor.constraint(equalTo: widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 150),
            capacity.widthAnchor.constraint(equalTo: widthAnchor),
            message.widthAnchor.constraint(equalTo: widthAnchor),
        ])
        refreshControls()
    }

    required init(coder: NSCoder) { fatalError("MemorySettingsView is initialized in code.") }

    func update(content: String, loadError: InterfaceText?, editable: Bool) {
        self.editable = editable
        if saved != content || self.loadError != loadError {
            saved = content
            self.loadError = loadError
            resetDrafts()
        } else {
            refreshControls()
        }
    }

    func resetDrafts() {
        draft = saved
        editor.string = saved
        message.setText(loadError ?? "")
        refreshControls()
    }

    func handlesPaste(in fieldEditor: NSText) -> Bool { fieldEditor === editor }

    func textDidChange(_ notification: Notification) {
        draft = editor.string
        if loadError == nil { message.setText("") }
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

    @objc private func saveContent() {
        window?.makeFirstResponder(nil)
        draft = editor.string
        do {
            saved = try onSave(draft)
            draft = saved
            editor.string = saved
            message.setText("已保存。")
        } catch {
            message.setText(InterfaceText(error: error))
        }
        refreshControls()
    }

    private func refreshControls() {
        let used = draft.utf8.count
        let remaining = CorrectionMemory.limit - used
        capacity.setText(remaining >= 0
            ? "剩余 \(remaining) / \(CorrectionMemory.limit) 字节"
            : "超过 \(-remaining) 字节")
        capacity.textColor = remaining >= 0 ? .secondaryLabelColor : .systemRed
        let canEdit = editable && loadError == nil
        editor.isEditable = canEdit
        save.isEnabled = canEdit && draft != saved && remaining >= 0
    }
}
