import AppKit

@MainActor
final class StatusMenu: NSObject {
    static let idleIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "StatusVTemplate", withExtension: "pdf"),
              let image = NSImage(contentsOf: url), image.isValid else { return nil }
        image.isTemplate = true
        return image
    }()

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let status = NSMenuItem()
    private let lastTranscript = NSMenuItem()
    private let lastTranscriptLabel = NSTextField(labelWithString: "")
    private let sources = Configuration.Source.allCases.map { source in
        let title = source == .plan || source == .payAsYouGo
            ? "\(source.title) · \(QwenRecognizer.defaultModel)" : source.title
        return NSMenuItem(title: title, action: #selector(useSource(_:)), keyEquivalent: "")
    }
    private let settings = NSMenuItem(title: "服务设置…", action: #selector(openSettings), keyEquivalent: "")
    private let shortcut = NSMenuItem(title: "修改快捷键…", action: #selector(editShortcut), keyEquivalent: "")
    private let quit = NSMenuItem(title: "退出 VoxInput", action: #selector(quitApp), keyEquivalent: "q")
    private let selectSource: (Configuration.Source) throws -> Void
    private let editRecognition: () -> Void
    private let changeShortcut: (String) throws -> Void
    private let startRefine: () -> Void
    private let refine = NSMenuItem(title: "用补充服务重新识别", action: #selector(refineLast), keyEquivalent: "")
    private var hotKey = ""
    private var errorMessage: String?
    private var notice: String?
    private var transcript = ""
    private var shortcutEditor: ShortcutEditor?
    var editingShortcut: Bool { shortcutEditor?.window?.isKeyWindow == true }
    var revealError: ((String) -> Void)?

    init(selectSource: @escaping (Configuration.Source) throws -> Void,
         editRecognition: @escaping () -> Void,
         changeShortcut: @escaping (String) throws -> Void,
         startRefine: @escaping () -> Void) {
        self.selectSource = selectSource
        self.editRecognition = editRecognition
        self.changeShortcut = changeShortcut
        self.startRefine = startRefine
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        status.title = "空闲"
        menu.addItem(status)
        configureLastTranscript()
        menu.addItem(lastTranscript)
        refine.target = self
        refine.isEnabled = false
        menu.addItem(refine)
        menu.addItem(.separator())
        status.target = self
        for (source, row) in zip(Configuration.Source.allCases, sources) {
            row.target = self
            row.representedObject = source.rawValue
            menu.addItem(row)
        }
        menu.addItem(.separator())
        for row in [settings, shortcut] {
            row.target = self
            menu.addItem(row)
        }
        menu.addItem(.separator())
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
    }

    static func refiningStatus(serviceTitle: String?) -> String {
        let name = serviceTitle.flatMap { $0.isEmpty ? nil : $0 } ?? "补充服务"
        return "正在补充识别 · \(name)"
    }

    func update(state: DictationController.State, source: Configuration.Source, localModel: LocalModel,
                hotKey: String, canRefine: Bool, supplementTitle: String? = nil,
                feedback: FeedbackSnapshot? = nil) {
        self.hotKey = hotKey
        let (label, symbol) = {
            if state == .idle, errorMessage != nil {
                return ("上次听写失败 · 查看原因", "exclamationmark.circle")
            }
            if let feedback, feedback.kind != .hidden {
                return (feedback.menuTitle, feedback.symbolName)
            }
            return switch state {
            case .idle:
                if let notice {
                    (notice, "info.circle")
                } else {
                    ("空闲", "mic")
                }
            case .recording: ("正在录音", FeedbackState.symbolName(for: .recording))
            case .recognizing: ("正在识别", FeedbackState.symbolName(for: .recognizing(sourceTitle: "", uploading: false)))
            case .refining: (Self.refiningStatus(serviceTitle: supplementTitle), FeedbackState.symbolName(for: FeedbackState.refiningKind(serviceTitle: supplementTitle)))
            case .writing: ("正在输入", FeedbackState.symbolName(for: .writing(.submittingPaste)))
            }
        }()
        status.title = label
        status.action = state == .idle && errorMessage != nil ? #selector(showDictationError) : nil
        status.isEnabled = status.action != nil
        let idleIcon = state == .idle && errorMessage == nil ? Self.idleIcon : nil
        item.button?.image = idleIcon ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.button?.setAccessibilityLabel("VoxInput，\(label)")
        item.button?.toolTip = "VoxInput · \(label)"
        for (candidate, row) in zip(Configuration.Source.allCases, sources) {
            if candidate == .local { row.title = "本地 · \(localModel.title)" }
            row.state = source == candidate ? .on : .off
        }
        shortcut.title = hotKey.isEmpty ? "设置快捷键…" : "修改快捷键…   \(HotKey.displayName(hotKey))"
        shortcut.setAccessibilityLabel("修改快捷键，当前：\(HotKey.displayName(hotKey, spoken: true))")
        for row in sources + [settings, shortcut] { row.isEnabled = state == .idle }
        refine.isEnabled = state == .idle && canRefine
        lastTranscript.isHidden = transcript.isEmpty || state != .idle
    }

    func setError(_ message: String?) {
        errorMessage = message
        if message != nil { notice = nil }
    }

    func setNotice(_ message: String?) {
        notice = message
        if message != nil { errorMessage = nil }
    }

    func setLastTranscript(_ text: String) {
        transcript = text
        lastTranscriptLabel.stringValue = "上次：\(text)"
        lastTranscriptLabel.toolTip = text
        lastTranscriptLabel.setAccessibilityValue(text)
    }

    func previewActiveShortcut() { shortcutEditor?.showCurrentShortcut() }

    @objc private func showDictationError() {
        if let errorMessage { revealError?(errorMessage) }
    }

    @objc private func copyLastTranscript() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(transcript, forType: .string) else {
            showError("复制失败", AudioInputError("无法写入剪贴板。"))
            return
        }
    }

    @objc private func clearLastTranscript() {
        transcript = ""
        lastTranscript.isHidden = true
        lastTranscriptLabel.stringValue = ""
        lastTranscriptLabel.toolTip = nil
        lastTranscriptLabel.setAccessibilityValue(nil)
    }

    @objc private func useSource(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String,
              let source = Configuration.Source(rawValue: value) else { return }
        do { try selectSource(source) }
        catch { showError("无法切换识别来源", error) }
    }

    @objc private func refineLast() { startRefine() }

    @objc private func openSettings() { editRecognition() }

    @objc private func editShortcut() {
        if shortcutEditor == nil { shortcutEditor = ShortcutEditor(save: changeShortcut) }
        shortcutEditor?.open(current: hotKey)
    }

    private func showError(_ title: String, _ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        alert.runModal()
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    private func configureLastTranscript() {
        let copy = NSButton(title: "复制", target: self, action: #selector(copyLastTranscript))
        let clear = NSButton(title: "清空", target: self, action: #selector(clearLastTranscript))
        for button in [copy, clear] {
            button.controlSize = .small
            button.bezelStyle = .recessed
        }
        lastTranscriptLabel.lineBreakMode = .byTruncatingTail
        lastTranscriptLabel.cell?.truncatesLastVisibleLine = true
        lastTranscriptLabel.cell?.wraps = false
        lastTranscriptLabel.setAccessibilityLabel("上一次识别文本")

        let row = NSStackView(views: [lastTranscriptLabel, NSView(), copy, clear])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            content.heightAnchor.constraint(equalToConstant: 28),
            lastTranscriptLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        lastTranscript.view = content
        lastTranscript.isHidden = true
    }

    static func selfCheck() throws {
        let deepSeek = refiningStatus(serviceTitle: Configuration.Source.deepSeek.title)
        guard deepSeek == "正在补充识别 · DeepSeek ASR" else {
            throw AudioInputError("The in-progress supplement status should include the configured service name.")
        }
        guard refiningStatus(serviceTitle: nil) == "正在补充识别 · 补充服务",
              refiningStatus(serviceTitle: "") == "正在补充识别 · 补充服务" else {
            throw AudioInputError("A missing supplement title should still describe the in-progress request.")
        }
    }
}
