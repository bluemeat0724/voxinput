import AppKit
import Carbon

@MainActor
final class ShortcutEditor: NSWindowController, NSWindowDelegate {
    private let current = NSTextField(labelWithString: "")
    private let candidate = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let saveButton = NSButton(localizedTitle: "保存", target: nil, action: nil)
    private let defaultShortcut: String
    private let save: (String) throws -> Void
    private var monitor: Any?
    private var activeShortcut = ""
    private var pending: String?
    private var commandGesture = CommandGesture()

    init(title: InterfaceText = "修改听写快捷键", defaultShortcut: String = Configuration.defaultHotKey,
         save: @escaping (String) throws -> Void) {
        self.defaultShortcut = defaultShortcut
        self.save = save
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 210),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        InterfaceCopy.set(window, "title", title) { $0.title = $1 }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        current.textColor = .secondaryLabelColor
        candidate.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.preferredMaxLayoutWidth = 350
        let reset = NSButton(localizedTitle: "恢复默认", target: self, action: #selector(restoreDefault))
        let cancel = NSButton(localizedTitle: "取消", target: self, action: #selector(cancelEditing))
        cancel.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(saveShortcut)
        saveButton.keyEquivalent = "\r"
        window.defaultButtonCell = saveButton.cell as? NSButtonCell
        let actions = NSStackView(views: [reset, NSView(), cancel, saveButton])
        actions.spacing = 8

        let content = NSView()
        window.contentView = content
        let body = NSStackView(views: [current, candidate, hint, actions])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 10
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            body.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            body.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
            hint.widthAnchor.constraint(equalTo: body.widthAnchor),
            hint.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            actions.widthAnchor.constraint(equalTo: body.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func open(current name: String) {
        if window?.isVisible != true {
            activeShortcut = name
            current.setText("当前：\(HotKey.displayText(name))")
            current.setLocalizedAccessibilityLabel("当前快捷键：\(HotKey.displayText(name, spoken: true))")
            preview(nil)
        }
        showWindow(nil)
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown,
                                                              .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            if event.type == .flagsChanged {
                if let side = self.commandGesture.flagsChanged(keyCode: event.keyCode, flags: event.modifierFlags) {
                    self.preview(side.rawValue)
                }
                return event
            }
            self.commandGesture.reset()
            guard event.type == .keyDown else { return event }
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            switch Int(event.keyCode) {
            case kVK_Tab where flags.isEmpty || flags == .shift: return event
            case kVK_Space where flags.isEmpty && window.firstResponder is NSButton: return event
            case kVK_Escape where flags.isEmpty, kVK_Return where flags.isEmpty,
                 kVK_ANSI_KeypadEnter where flags.isEmpty: return event
            default: break
            }
            if !event.isARepeat {
                self.preview(HotKey.capturedName(keyCode: event.keyCode, flags: flags), invalidKey: true)
            }
            return nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        removeMonitor()
    }

    func windowWillClose(_ notification: Notification) {
        removeMonitor()
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        commandGesture.reset()
    }

    func showCurrentShortcut() { preview(activeShortcut) }

    @objc private func restoreDefault() { preview(defaultShortcut) }

    @objc private func cancelEditing() { close() }

    @objc private func saveShortcut() {
        guard let pending, pending != activeShortcut else { return }
        do {
            try save(pending)
            close()
        } catch {
            hint.setText(InterfaceText(error: error))
            hint.textColor = .labelColor
            NSAccessibility.post(element: hint, notification: .valueChanged)
        }
    }

    private func preview(_ name: String?, invalidKey: Bool = false) {
        pending = name
        candidate.setText(name.map { HotKey.displayText($0) } ?? "按下新的组合键")
        candidate.setLocalizedAccessibilityLabel(name.map { "新快捷键：\(HotKey.displayText($0, spoken: true))" }
                                        ?? "按下新的组合键")
        saveButton.isEnabled = name != nil && name != activeShortcut
        hint.textColor = .secondaryLabelColor
        switch name {
        case .some(activeShortcut): hint.setText("这组快捷键已在使用。")
        case .some: hint.setText("按回车保存，或按 Esc 取消。")
        case nil where invalidKey: hint.setText("请单按左或右 Command，或用修饰键搭配字母、数字或空格。")
        case nil: hint.setText("单按并松开左或右 Command，或按下一个组合键。")
        }
        NSAccessibility.post(element: candidate, notification: .valueChanged)
    }
}
