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
    private let settings = NSMenuItem(localizedTitle: "设置…", action: #selector(openSettings), keyEquivalent: "")
    private let shortcut = NSMenuItem(localizedTitle: "修改快捷键…", action: #selector(editShortcut), keyEquivalent: "")
    private let quit = NSMenuItem(localizedTitle: "退出 VoxInput", action: #selector(quitApp), keyEquivalent: "q")
    private let selectSource: (Configuration.Source) throws -> Void
    private let editRecognition: () -> Void
    private let openRewrite: () -> Void
    private let changeShortcut: (String) throws -> Void
    private let changeRewriteShortcut: (String) throws -> Void
    private let selectRewriteTemplate: (UUID) -> Void
    private let startRefine: () -> Void
    private let clearTranscript: () -> Void
    private let refine = NSMenuItem(localizedTitle: "增强上次听写", action: #selector(refineLast), keyEquivalent: "")
    private let rewriteMenu = NSMenuItem(localizedTitle: "改写模板", action: nil, keyEquivalent: "")
    private let rewriteSubmenu = NSMenu()
    private let enhancementDetails = NSMenuItem(localizedTitle: "查看增强详情…", action: #selector(showEnhancementIssue),
                                                keyEquivalent: "")
    var enhancementIssue: InterfaceText?
    private var hotKey = ""
    private var rewriteHotKey = RewriteSettings.defaultHotKey
    private var errorMessage: InterfaceText?
    private var errorTitle: InterfaceText = "上次听写失败"
    private var notice: InterfaceText?
    private var transcript = ""
    private var shortcutEditor: ShortcutEditor?
    private var rewriteShortcutEditor: ShortcutEditor?
    var editingShortcut: Bool {
        shortcutEditor?.window?.isKeyWindow == true || rewriteShortcutEditor?.window?.isKeyWindow == true
    }

    init(selectSource: @escaping (Configuration.Source) throws -> Void,
         editRecognition: @escaping () -> Void,
         openRewrite: @escaping () -> Void,
         changeShortcut: @escaping (String) throws -> Void,
         changeRewriteShortcut: @escaping (String) throws -> Void,
         selectRewriteTemplate: @escaping (UUID) -> Void,
         startRefine: @escaping () -> Void,
         clearTranscript: @escaping () -> Void) {
        self.selectSource = selectSource
        self.editRecognition = editRecognition
        self.openRewrite = openRewrite
        self.changeShortcut = changeShortcut
        self.changeRewriteShortcut = changeRewriteShortcut
        self.selectRewriteTemplate = selectRewriteTemplate
        self.startRefine = startRefine
        self.clearTranscript = clearTranscript
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        status.title = localized("空闲")
        menu.addItem(status)
        enhancementDetails.target = self
        enhancementDetails.isHidden = true
        menu.addItem(enhancementDetails)
        configureLastTranscript()
        menu.addItem(lastTranscript)
        refine.target = self
        refine.isEnabled = false
        menu.addItem(refine)
        rewriteSubmenu.autoenablesItems = false
        rewriteMenu.submenu = rewriteSubmenu
        menu.addItem(rewriteMenu)
        menu.addItem(.separator())
        status.target = self
        for (source, row) in zip(Configuration.Source.allCases, sources) {
            row.target = self
            row.representedObject = source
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

    func update(state: DictationController.State, source: Configuration.Source, localModel: LocalModel,
                hotKey: String, canRefine: Bool,
                rewriteEnabled: Bool, rewriteHotKey: String, rewriteTemplates: [RewriteTemplate],
                activeRewriteTemplate: RewriteTemplate?,
                feedback: FeedbackSnapshot? = nil) {
        self.hotKey = hotKey
        self.rewriteHotKey = rewriteHotKey
        let (label, symbol) = {
            if state == .idle, errorMessage != nil {
                return (localized("\(errorTitle) · 查看原因"), "exclamationmark.circle")
            }
            if let feedback, feedback.kind != .hidden {
                return (feedback.menuTitle, feedback.symbolName)
            }
            return switch state {
            case .idle:
                if let notice {
                    (notice.string, "info.circle")
                } else {
                    (localized("空闲"), "mic")
                }
            case .recording: (localized("正在录音"), FeedbackState.symbolName(for: .recording))
            case .recognizing: (localized("正在识别"), FeedbackState.symbolName(for: .recognizing(sourceTitle: "", uploading: false)))
            case .refining: (localized("正在增强"), "arrow.triangle.2.circlepath")
            case .rewriting: (localized("正在改写"), "wand.and.stars")
            case .writing: (localized("正在输入"), FeedbackState.symbolName(for: .writing(.submittingPaste)))
            }
        }()
        status.title = label
        status.action = state == .idle && errorMessage != nil ? #selector(showDictationError) : nil
        status.isEnabled = status.action != nil
        enhancementDetails.isHidden = state != .idle || enhancementIssue == nil
        let idleIcon = state == .idle && errorMessage == nil ? Self.idleIcon : nil
        item.button?.image = idleIcon ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.button?.setAccessibilityLabel("VoxInput，\(label)")
        item.button?.toolTip = "VoxInput · \(label)"
        for (candidate, row) in zip(Configuration.Source.allCases, sources) {
            switch candidate {
            case .local: row.title = localized("本地 · \(localModel.title)")
            case .plan, .payAsYouGo: row.title = "\(candidate.title) · \(QwenRecognizer.defaultModel)"
            default: row.title = candidate.title
            }
            row.state = source == candidate ? .on : .off
        }
        shortcut.title = hotKey.isEmpty ? localized("设置快捷键…") : localized("修改快捷键…   \(HotKey.displayName(hotKey))")
        shortcut.setAccessibilityLabel(localized("修改快捷键，当前：\(HotKey.displayName(hotKey, spoken: true))"))
        for row in sources + [settings, shortcut] { row.isEnabled = state == .idle }
        refine.isEnabled = state == .idle && canRefine
        updateRewriteSubmenu(
            enabled: rewriteEnabled,
            templates: rewriteTemplates,
            active: activeRewriteTemplate,
            interactive: state == .idle
        )
        lastTranscript.isHidden = transcript.isEmpty || state != .idle
    }

    private func updateRewriteSubmenu(
        enabled: Bool, templates: [RewriteTemplate], active: RewriteTemplate?, interactive: Bool
    ) {
        if !enabled {
            rewriteMenu.title = localized("改写模板（已停用）")
        } else if let active {
            rewriteMenu.title = localized("改写模板 · \(active.displayName)")
        } else {
            rewriteMenu.title = localized("改写模板")
        }
        rewriteMenu.isEnabled = interactive
        rewriteSubmenu.removeAllItems()
        for template in templates {
            let entry = NSMenuItem(title: template.displayName.string, action: #selector(pickRewriteTemplate(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = template.id
            entry.state = template.id == active?.id ? .on : .off
            entry.isEnabled = interactive
            rewriteSubmenu.addItem(entry)
        }
        if !templates.isEmpty { rewriteSubmenu.addItem(.separator()) }
        let manage = NSMenuItem(localizedTitle: "管理改写模板…", action: #selector(manageRewriteTemplates), keyEquivalent: "")
        manage.target = self
        manage.isEnabled = interactive
        rewriteSubmenu.addItem(manage)
    }

    func updateElapsed(feedback: FeedbackSnapshot) {
        guard feedback.kind == .recording else { return }
        let label = feedback.menuTitle
        status.title = label
        item.button?.setAccessibilityLabel("VoxInput，\(label)")
        item.button?.toolTip = "VoxInput · \(label)"
    }

    func setError(_ message: InterfaceText?, title: InterfaceText = "上次听写失败") {
        errorMessage = message
        errorTitle = title
        if message != nil { notice = nil }
    }

    func setNotice(_ message: InterfaceText?) {
        notice = message
        if message != nil { errorMessage = nil }
    }

    func setLastTranscript(_ text: String) {
        transcript = text
        lastTranscriptLabel.setText("上次：\(text)")
        lastTranscriptLabel.toolTip = text
        lastTranscriptLabel.setAccessibilityValue(text)
    }

    func previewActiveShortcut() {
        if shortcutEditor?.window?.isKeyWindow == true {
            shortcutEditor?.showCurrentShortcut()
        } else if rewriteShortcutEditor?.window?.isKeyWindow == true {
            rewriteShortcutEditor?.showCurrentShortcut()
        }
    }

    @objc private func showDictationError() {
        if let errorMessage { showError(errorTitle, AudioInputError(errorMessage)) }
    }

    @objc private func showEnhancementIssue() {
        if let enhancementIssue { showError("增强详情", AudioInputError(enhancementIssue)) }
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
        lastTranscriptLabel.setText("")
        lastTranscriptLabel.toolTip = nil
        lastTranscriptLabel.setAccessibilityValue(nil)
        notice = nil
        enhancementIssue = nil
        clearTranscript()
    }

    @objc private func useSource(_ item: NSMenuItem) {
        guard let source = item.representedObject as? Configuration.Source else { return }
        do { try selectSource(source) }
        catch { showError("无法切换识别来源", error) }
    }

    @objc private func refineLast() { startRefine() }

    @objc private func pickRewriteTemplate(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        selectRewriteTemplate(id)
    }

    @objc private func manageRewriteTemplates() { openRewrite() }

    @objc private func openSettings() { editRecognition() }

    @objc func editShortcut() {
        if shortcutEditor == nil { shortcutEditor = ShortcutEditor(save: changeShortcut) }
        shortcutEditor?.open(current: hotKey)
    }

    @objc func editRewriteShortcut() {
        if rewriteShortcutEditor == nil {
            rewriteShortcutEditor = ShortcutEditor(
                title: "修改改写快捷键",
                defaultShortcut: RewriteSettings.defaultHotKey,
                save: changeRewriteShortcut
            )
        }
        rewriteShortcutEditor?.open(current: rewriteHotKey)
    }

    private func showError(_ title: InterfaceText, _ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title.string
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: localized("好"))
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        alert.runModal()
    }

    @objc private func quitApp() { NSApp.terminate(nil) }

    private func configureLastTranscript() {
        let copy = NSButton(localizedTitle: "复制", target: self, action: #selector(copyLastTranscript))
        let clear = NSButton(localizedTitle: "清空", target: self, action: #selector(clearLastTranscript))
        for button in [copy, clear] {
            button.controlSize = .small
            button.bezelStyle = .recessed
        }
        lastTranscriptLabel.lineBreakMode = .byTruncatingTail
        lastTranscriptLabel.cell?.truncatesLastVisibleLine = true
        lastTranscriptLabel.cell?.wraps = false
        lastTranscriptLabel.setLocalizedAccessibilityLabel("上一次识别文本")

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
}
