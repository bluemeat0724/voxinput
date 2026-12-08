import AppKit

enum StatusOverlayLayout {
    static let bottomPadding: CGFloat = 28
    static let horizontalInset: CGFloat = 20
    static let capsuleSize = NSSize(width: 280, height: 40)
    static let cardWidth: CGFloat = 320
    /// Background visual-effect alpha when Reduce Transparency is off. Labels sit in a
    /// sibling view and stay fully opaque.
    static let backgroundAlpha: CGFloat = 0.76
    static let reducedTransparencyBackgroundAlpha: CGFloat = 1

    static func backgroundAlpha(reduceTransparency: Bool) -> CGFloat {
        reduceTransparency ? reducedTransparencyBackgroundAlpha : backgroundAlpha
    }

    static func defaultFrame(for contentSize: NSSize, in visible: NSRect) -> NSRect {
        let limited = limitedSize(contentSize, in: visible)
        let x = visible.midX - limited.width / 2
        let y = visible.minY + bottomPadding
        return clamped(NSRect(x: x, y: y, width: limited.width, height: limited.height), in: visible)
    }

    /// Places the overlay at the bottom center when `relativeCenter` is nil.
    /// Otherwise sizes it around that relative point in `visible` and clamps it
    /// so the whole frame stays inside the inset visible area.
    static func frame(for contentSize: NSSize, in visible: NSRect, relativeCenter: CGPoint? = nil) -> NSRect {
        guard let relativeCenter else {
            return defaultFrame(for: contentSize, in: visible)
        }
        let limited = limitedSize(contentSize, in: visible)
        let center = CGPoint(
            x: visible.minX + relativeCenter.x * visible.width,
            y: visible.minY + relativeCenter.y * visible.height
        )
        let proposed = NSRect(
            x: center.x - limited.width / 2,
            y: center.y - limited.height / 2,
            width: limited.width,
            height: limited.height
        )
        return clamped(proposed, in: visible)
    }

    static func limitedSize(_ contentSize: NSSize, in visible: NSRect) -> NSSize {
        let maxWidth = max(120, visible.width - horizontalInset * 2)
        let maxHeight = max(40, visible.height - bottomPadding * 2)
        return NSSize(width: min(contentSize.width, maxWidth), height: min(contentSize.height, maxHeight))
    }

    static func clamped(_ frame: NSRect, in visible: NSRect) -> NSRect {
        var rect = frame
        let minX = visible.minX + horizontalInset
        let maxX = visible.maxX - horizontalInset
        let minY = visible.minY + bottomPadding
        let maxY = visible.maxY - bottomPadding
        let maxWidth = max(120, maxX - minX)
        let maxHeight = max(40, maxY - minY)
        rect.size.width = min(rect.width, maxWidth)
        rect.size.height = min(rect.height, maxHeight)
        if rect.minX < minX { rect.origin.x = minX }
        if rect.maxX > maxX { rect.origin.x = maxX - rect.width }
        if rect.minY < minY { rect.origin.y = minY }
        if rect.maxY > maxY { rect.origin.y = maxY - rect.height }
        return rect
    }

    static func relativeCenter(of frame: NSRect, in visible: NSRect) -> CGPoint {
        let width = max(visible.width, 1)
        let height = max(visible.height, 1)
        return CGPoint(x: (frame.midX - visible.minX) / width, y: (frame.midY - visible.minY) / height)
    }

    static func showsIndeterminateProgress(_ kind: FeedbackKind, reduceMotion: Bool) -> Bool {
        guard !reduceMotion else { return false }
        switch kind {
        case .preparingModel, .recognizing, .refining, .correcting, .rewriting, .writing: return true
        default: return false
        }
    }

    static func selfCheck() throws {
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 860)
        let capsule = frame(for: capsuleSize, in: visible)
        guard abs(capsule.midX - visible.midX) < 0.5 else {
            throw AudioInputError("The default overlay should stay anchored at the horizontal center.")
        }
        guard abs(capsule.minY - (visible.minY + bottomPadding)) < 0.5 else {
            throw AudioInputError("The default overlay should sit above the Dock-safe visible frame.")
        }
        let tight = frame(for: NSSize(width: 2000, height: 40), in: NSRect(x: 100, y: 50, width: 400, height: 300))
        guard tight.width <= 400 - horizontalInset * 2 + 0.5, tight.minX >= 100 else {
            throw AudioInputError("A wide overlay must be clamped inside the visible frame.")
        }

        let relative = CGPoint(x: 0.25, y: 0.6)
        let placed = frame(for: capsuleSize, in: visible, relativeCenter: relative)
        let expected = CGPoint(x: visible.minX + relative.x * visible.width, y: visible.minY + relative.y * visible.height)
        guard abs(placed.midX - expected.x) < 0.5, abs(placed.midY - expected.y) < 0.5 else {
            throw AudioInputError("A remembered position should be restored around its relative center.")
        }
        let grown = frame(for: NSSize(width: 320, height: 80), in: visible, relativeCenter: relative)
        guard abs(grown.midX - placed.midX) < 0.5, abs(grown.midY - placed.midY) < 0.5 else {
            throw AudioInputError("A size change must not jump a remembered overlay back to the default corner.")
        }
        let defaultGrown = frame(for: NSSize(width: 320, height: 80), in: visible)
        guard abs(defaultGrown.midY - grown.midY) > 20 else {
            throw AudioInputError("A remembered placement must not be confused with the default bottom center.")
        }

        let shrunk = NSRect(x: 200, y: 100, width: 500, height: 400)
        let offscreen = frame(for: capsuleSize, in: shrunk, relativeCenter: CGPoint(x: 0.99, y: 0.01))
        let inner = shrunk.insetBy(dx: horizontalInset, dy: bottomPadding)
        guard inner.contains(offscreen) || (
            offscreen.minX >= inner.minX - 0.5 && offscreen.maxX <= inner.maxX + 0.5
                && offscreen.minY >= inner.minY - 0.5 && offscreen.maxY <= inner.maxY + 0.5
        ) else {
            throw AudioInputError("A remembered position must be clamped inside the visible area after a screen change.")
        }

        let recovered = relativeCenter(of: placed, in: visible)
        guard abs(recovered.x - relative.x) < 0.002, abs(recovered.y - relative.y) < 0.002 else {
            throw AudioInputError("Relative position serialization should round-trip the overlay center.")
        }

        try expect(backgroundAlpha(reduceTransparency: false), backgroundAlpha,
                   "The default background should use the documented overlay alpha.")
        try expect(backgroundAlpha(reduceTransparency: true), reducedTransparencyBackgroundAlpha,
                   "Reduce Transparency should keep the overlay background fully opaque.")

        try expectProgress(false, .recording, reduceMotion: false,
                           "Recording should use elapsed time, not a busy indicator that could be read as level.")
        try expectProgress(true, .preparingModel(modelTitle: "SenseVoice Small · Core ML INT8"), reduceMotion: false,
                           "Model preparation should show an indeterminate indicator.")
        try expectProgress(true, .recognizing(sourceTitle: "DeepSeek ASR", uploading: true), reduceMotion: false,
                           "Recognition should show an indeterminate indicator, not a percentage.")
        try expectProgress(true, .refining(serviceTitle: "DeepSeek ASR"), reduceMotion: false,
                           "Supplement recognition should show an indeterminate indicator.")
        try expectProgress(true, .writing(.submittingPaste), reduceMotion: false,
                           "Writing should show an indeterminate indicator.")
        try expectProgress(false, .recognizing(sourceTitle: "", uploading: false), reduceMotion: true,
                           "Reduce Motion should not add decorative in-progress animation.")
        try expectProgress(false, .pasted, reduceMotion: false,
                           "Completed results should not keep a progress indicator.")
    }

    private static func expect(_ actual: CGFloat, _ expected: CGFloat, _ message: String) throws {
        guard abs(actual - expected) < 0.001 else { throw AudioInputError(.verbatim(message)) }
    }

    private static func expectProgress(_ expected: Bool, _ kind: FeedbackKind, reduceMotion: Bool, _ message: String) throws {
        guard showsIndeterminateProgress(kind, reduceMotion: reduceMotion) == expected else {
            throw AudioInputError(.verbatim(message))
        }
    }
}

@MainActor
final class StatusOverlay: NSObject {
    static let centerXKey = "overlayRelativeX"
    static let centerYKey = "overlayRelativeY"

    private let preferences: UserDefaults
    private let workspaceNotifications: NotificationCenter
    private let reduceTransparency: () -> Bool
    private let reduceMotion: () -> Bool
    private var panel: StatusOverlayPanel?
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let stack = NSStackView()
    private let header = NSStackView()
    private let effect = NSVisualEffectView()
    private var cardWidth: NSLayoutConstraint?
    private var chrome: OverlayChromeView?
    private var currentKind: FeedbackKind = .hidden
    private var observingScreens = false

    init(
        preferences: UserDefaults,
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
        reduceTransparency: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency },
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.preferences = preferences
        self.workspaceNotifications = workspaceNotifications
        self.reduceTransparency = reduceTransparency
        self.reduceMotion = reduceMotion
        super.init()
        workspaceNotifications.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        workspaceNotifications.removeObserver(self)
    }

    func show(_ snapshot: FeedbackSnapshot, on screen: NSScreen?) {
        guard snapshot.kind != .hidden else {
            hide()
            return
        }
        let panel = installedPanel()
        apply(snapshot)
        reposition(preferred: screen)
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
    }

    func hide() {
        currentKind = .hidden
        spinner.stopAnimation(nil)
        panel?.orderOut(nil)
    }

    func refreshLanguage(_ snapshot: FeedbackSnapshot) {
        guard let panel, panel.isVisible else { return }
        apply(snapshot)
        reposition(preferred: panel.screen)
    }

    func updateElapsed(_ text: String?, accessibilityLabel: String, on screen: NSScreen?) {
        durationLabel.stringValue = text ?? ""
        durationLabel.isHidden = text == nil || text?.isEmpty == true
        panel?.contentView?.setAccessibilityLabel(accessibilityLabel)
        if let panel {
            stack.layoutSubtreeIfNeeded()
            if panel.isVisible {
                reposition(preferred: screen ?? panel.screen)
            }
        }
    }

    private func apply(_ snapshot: FeedbackSnapshot) {
        currentKind = snapshot.kind
        titleLabel.stringValue = snapshot.cardTitle
        detailLabel.stringValue = snapshot.cardDetail ?? ""
        detailLabel.isHidden = snapshot.cardDetail == nil
        icon.image = NSImage(systemSymbolName: snapshot.symbolName, accessibilityDescription: snapshot.cardTitle)
        let elapsed = snapshot.elapsedText
        durationLabel.stringValue = elapsed ?? ""
        durationLabel.isHidden = elapsed == nil
        applySpinner(for: snapshot.kind)
        applyBackgroundTransparency()
        panel?.contentView?.setAccessibilityLabel(snapshot.accessibilityLabel)
        panel?.contentView?.setAccessibilityRole(.group)
        if panel != nil {
            stack.layoutSubtreeIfNeeded()
        }
    }

    private func applySpinner(for kind: FeedbackKind) {
        let spin = StatusOverlayLayout.showsIndeterminateProgress(kind, reduceMotion: reduceMotion())
        spinner.isHidden = !spin
        if spin { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func applyBackgroundTransparency() {
        effect.alphaValue = StatusOverlayLayout.backgroundAlpha(reduceTransparency: reduceTransparency())
    }

    private func reposition(preferred: NSScreen?) {
        guard let panel, let chrome, let cardWidth else { return }
        let preferredScreen = preferred ?? panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = preferredScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let insets = stack.edgeInsets.left + stack.edgeInsets.right
        let accessories = header.arrangedSubviews.filter { $0 !== titleLabel && !$0.isHidden }
        let headerPadding = insets + accessories.reduce(0) { $0 + $1.fittingSize.width + header.spacing }
        let titleWidth = ceil(titleLabel.attributedStringValue.size().width)
        let desiredWidth = detailLabel.isHidden ? max(240, titleWidth + headerPadding + 4) : StatusOverlayLayout.cardWidth
        let proposedSize = NSSize(width: min(desiredWidth, StatusOverlayLayout.cardWidth), height: 0)
        let width = StatusOverlayLayout.limitedSize(proposedSize, in: visible).width
        cardWidth.constant = width
        titleLabel.preferredMaxLayoutWidth = max(1, width - headerPadding)
        detailLabel.preferredMaxLayoutWidth = max(1, width - insets)
        let size = chrome.fittingSize
        panel.setFrame(StatusOverlayLayout.frame(for: size, in: visible, relativeCenter: storedRelativeCenter()), display: true)
    }

    private func storedRelativeCenter() -> CGPoint? {
        guard preferences.object(forKey: Self.centerXKey) != nil,
              preferences.object(forKey: Self.centerYKey) != nil else { return nil }
        return CGPoint(
            x: preferences.double(forKey: Self.centerXKey),
            y: preferences.double(forKey: Self.centerYKey)
        )
    }

    private func persistCurrentPosition() {
        guard let panel, let screen = screenContaining(panel.frame) ?? panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let relative = StatusOverlayLayout.relativeCenter(of: panel.frame, in: visible)
        preferences.set(Double(relative.x), forKey: Self.centerXKey)
        preferences.set(Double(relative.y), forKey: Self.centerYKey)
    }

    private func screenContaining(_ frame: NSRect) -> NSScreen? {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first(where: { $0.visibleFrame.insetBy(dx: -1, dy: -1).contains(center) })
            ?? NSScreen.screens.first(where: { $0.frame.contains(center) })
    }

    private func installedPanel() -> StatusOverlayPanel {
        if let panel { return panel }
        let panel = StatusOverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 40),
                                       styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.title = "VoxInput"
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.ignoresMouseEvents = false

        let chrome = OverlayChromeView()
        chrome.wantsLayer = true
        chrome.layer?.cornerRadius = 16
        chrome.layer?.masksToBounds = true
        chrome.onDrag = { [weak self] frame in
            guard let self, let visible = self.screenContaining(frame)?.visibleFrame ?? self.panel?.screen?.visibleFrame else { return }
            self.panel?.setFrame(StatusOverlayLayout.clamped(frame, in: visible), display: true)
        }
        chrome.onDragEnded = { [weak self] in
            self?.persistCurrentPosition()
        }
        self.chrome = chrome

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.translatesAutoresizingMaskIntoConstraints = false

        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        icon.contentTintColor = .labelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        configureLabel(titleLabel)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        configureLabel(detailLabel)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        configureLabel(durationLabel)
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        durationLabel.textColor = .secondaryLabelColor
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setAccessibilityRole(.staticText)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setContentHuggingPriority(.required, for: .horizontal)
        spinner.setLocalizedAccessibilityLabel("正在处理")

        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.addArrangedSubview(icon)
        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(durationLabel)
        header.addArrangedSubview(spinner)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        stack.addArrangedSubview(header)
        stack.addArrangedSubview(detailLabel)
        header.translatesAutoresizingMaskIntoConstraints = false
        stack.wantsLayer = true
        chrome.addSubview(effect)
        chrome.addSubview(stack)
        panel.contentView = chrome
        let cardWidth = chrome.widthAnchor.constraint(equalToConstant: 240)
        self.cardWidth = cardWidth
        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            effect.topAnchor.constraint(equalTo: chrome.topAnchor),
            effect.bottomAnchor.constraint(equalTo: chrome.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            stack.topAnchor.constraint(equalTo: chrome.topAnchor),
            stack.bottomAnchor.constraint(equalTo: chrome.bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor,
                                          constant: -(stack.edgeInsets.left + stack.edgeInsets.right)),
            detailLabel.widthAnchor.constraint(equalTo: header.widthAnchor),
            cardWidth,
        ])
        chrome.setLocalizedAccessibilityHelp("可拖动到不遮挡输入位置的地方。")
        if !observingScreens {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(screensDidChange),
                name: NSApplication.didChangeScreenParametersNotification,
                object: nil
            )
            observingScreens = true
        }
        self.panel = panel
        return panel
    }

    private func configureLabel(_ label: NSTextField) {
        label.isEditable = false
        label.isSelectable = false
        label.isBezeled = false
        label.drawsBackground = false
        label.refusesFirstResponder = true
        label.alphaValue = 1
    }

    @objc private func screensDidChange() {
        guard let panel, panel.isVisible else { return }
        reposition(preferred: panel.screen)
    }

    @objc private func accessibilityDisplayOptionsDidChange() {
        guard currentKind != .hidden else { return }
        applyBackgroundTransparency()
        applySpinner(for: currentKind)
    }

    static func selfCheck() throws {
        let suite = "local.audio-input.overlay-check.\(UUID())"
        guard let preferences = UserDefaults(suiteName: suite) else {
            throw AudioInputError("Could not open isolated overlay preferences.")
        }
        defer { preferences.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        var reduceTransparency = false
        var reduceMotion = false
        let overlay = StatusOverlay(
            preferences: preferences,
            workspaceNotifications: center,
            reduceTransparency: { reduceTransparency },
            reduceMotion: { reduceMotion }
        )
        let recording = FeedbackSnapshot(generation: 1, kind: .recording, recordingStartedAt: 0)
        overlay.apply(recording)
        guard abs(overlay.effect.alphaValue - StatusOverlayLayout.backgroundAlpha) < 0.001 else {
            throw AudioInputError("Recording overlay should start with default background alpha.")
        }
        overlay.updateElapsed("00:05", accessibilityLabel: recording.accessibilityLabel, on: nil)
        reduceTransparency = true
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        guard abs(overlay.effect.alphaValue - StatusOverlayLayout.reducedTransparencyBackgroundAlpha) < 0.001 else {
            throw AudioInputError("Recording overlay must update background alpha immediately when Reduce Transparency turns on.")
        }
        reduceTransparency = false
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        guard abs(overlay.effect.alphaValue - StatusOverlayLayout.backgroundAlpha) < 0.001 else {
            throw AudioInputError("Recording overlay must restore background alpha when Reduce Transparency turns off.")
        }
        overlay.apply(FeedbackSnapshot(generation: 1, kind: .recognizing(sourceTitle: "DeepSeek ASR", uploading: true)))
        guard !overlay.spinner.isHidden else {
            throw AudioInputError("In-progress overlay should show spinner when Reduce Motion is off.")
        }
        reduceMotion = true
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        guard overlay.spinner.isHidden else {
            throw AudioInputError("In-progress overlay must hide spinner immediately when Reduce Motion turns on.")
        }
        overlay.hide()
        reduceTransparency = true
        center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        guard abs(overlay.effect.alphaValue - StatusOverlayLayout.backgroundAlpha) < 0.001 else {
            throw AudioInputError("Hidden overlay should ignore accessibility display option notifications.")
        }
    }

    static func textLayoutSelfCheck() throws {
        let overlay = StatusOverlay(preferences: .standard, reduceMotion: { true })
        let panel = overlay.installedPanel()
        InterfaceLanguage.$override.withValue(.english) {
            overlay.apply(FeedbackSnapshot(generation: 1, kind: .rewriting(
                templateName: "A long English template name that needs two lines in the feedback overlay"
            )))
            overlay.reposition(preferred: nil)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        guard overlay.titleLabel.bounds.height >= NSFont.systemFontSize * 2 else {
            throw AudioInputError("A long English feedback title must wrap without truncation.")
        }
    }
}

private final class StatusOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OverlayChromeView: NSView {
    var onDrag: ((NSRect) -> Void)?
    var onDragEnded: (() -> Void)?
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didDrag = false

    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) && !isHidden && alphaValue > 0 ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window.frame.origin
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        let mouse = NSEvent.mouseLocation
        if hypot(mouse.x - startMouse.x, mouse.y - startMouse.y) >= 2 { didDrag = true }
        var frame = window.frame
        frame.origin.x = startOrigin.x + (mouse.x - startMouse.x)
        frame.origin.y = startOrigin.y + (mouse.y - startMouse.y)
        onDrag?(frame)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStartMouse = nil
            dragStartOrigin = nil
            didDrag = false
        }
        if didDrag { onDragEnded?() }
    }
}
