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
    private let sources = Configuration.Source.allCases.map {
        NSMenuItem(title: $0.title, action: #selector(useSource(_:)), keyEquivalent: "")
    }
    private let settings = NSMenuItem(title: "识别设置…", action: #selector(openSettings), keyEquivalent: "")
    private let shortcut = NSMenuItem(title: "修改快捷键…", action: #selector(editShortcut), keyEquivalent: "")
    private let copyResult = NSMenuItem(title: "复制上次结果", action: #selector(copyLastResult), keyEquivalent: "")
    private let quit = NSMenuItem(title: "退出 AudioInput", action: #selector(quitApp), keyEquivalent: "q")
    private let selectSource: (Configuration.Source) throws -> Void
    private let editRecognition: () -> Void
    private let changeShortcut: (String) throws -> Void
    private let lastResult: () -> String?
    private var hotKey = ""
    private var errorMessage: String?
    private var shortcutEditor: ShortcutEditor?
    var editingShortcut: Bool { shortcutEditor?.window?.isKeyWindow == true }

    init(selectSource: @escaping (Configuration.Source) throws -> Void,
         editRecognition: @escaping () -> Void,
         changeShortcut: @escaping (String) throws -> Void,
         lastResult: @escaping () -> String?) {
        self.selectSource = selectSource
        self.editRecognition = editRecognition
        self.changeShortcut = changeShortcut
        self.lastResult = lastResult
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        status.title = "空闲"
        menu.addItem(status)
        menu.addItem(.separator())
        status.target = self
        for (source, row) in zip(Configuration.Source.allCases, sources) {
            row.target = self
            row.representedObject = source.rawValue
            menu.addItem(row)
        }
        menu.addItem(.separator())
        for row in [settings, shortcut, copyResult] {
            row.target = self
            menu.addItem(row)
        }
        menu.addItem(.separator())
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
    }

    func update(state: DictationController.State, source: Configuration.Source, hotKey: String) {
        self.hotKey = hotKey
        let (label, symbol) = switch state {
        case .idle: errorMessage == nil ? ("空闲", "mic") : ("上次听写失败 · 查看原因", "exclamationmark.circle")
        case .recording: ("正在录音", "mic.fill")
        case .recognizing: ("正在识别", "waveform")
        case .writing: ("正在写入", "text.cursor")
        }
        status.title = label
        status.action = state == .idle && errorMessage != nil ? #selector(showDictationError) : nil
        status.isEnabled = status.action != nil
        let idleIcon = state == .idle && errorMessage == nil ? Self.idleIcon : nil
        item.button?.image = idleIcon ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.button?.setAccessibilityLabel("AudioInput，\(label)")
        item.button?.toolTip = "AudioInput · \(label)"
        for (candidate, row) in zip(Configuration.Source.allCases, sources) {
            row.state = source == candidate ? .on : .off
        }
        shortcut.title = hotKey.isEmpty ? "设置快捷键…" : "修改快捷键…   \(HotKey.displayName(hotKey))"
        shortcut.setAccessibilityLabel("修改快捷键，当前：\(HotKey.displayName(hotKey, spoken: true))")
        for row in sources + [settings, shortcut] { row.isEnabled = state == .idle }
        copyResult.isEnabled = state != .writing && lastResult() != nil
    }

    func setError(_ message: String?) { errorMessage = message }

    func previewActiveShortcut() { shortcutEditor?.showCurrentShortcut() }

    @objc private func showDictationError() {
        if let errorMessage { showError("听写失败", AudioInputError(errorMessage)) }
    }

    @objc private func useSource(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String,
              let source = Configuration.Source(rawValue: value) else { return }
        do { try selectSource(source) }
        catch { showError("无法切换识别来源", error) }
    }

    @objc private func openSettings() { editRecognition() }

    @objc private func editShortcut() {
        if shortcutEditor == nil { shortcutEditor = ShortcutEditor(save: changeShortcut) }
        shortcutEditor?.open(current: hotKey)
    }

    @objc private func copyLastResult() {
        guard copyResult.isEnabled, let text = lastResult() else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !pasteboard.setString(text, forType: .string) {
            showError("无法复制上次结果", AudioInputError("无法写入剪贴板。请重试。"))
        }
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
}
