import AppKit

enum FeedbackGlowEvent {
    case recordingStarted
    case recordingStopped
    case completed
}

@MainActor
final class FeedbackPresenter {
    private let overlay: StatusOverlay
    private let glow: ScreenGlow
    private var snapshot = FeedbackSnapshot.hidden
    private var dismissTask: Task<Void, Never>?
    var onChange: ((FeedbackSnapshot) -> Void)?

    private(set) var generation: UInt64 = 0

    init(preferences: UserDefaults) {
        overlay = StatusOverlay(preferences: preferences)
        glow = ScreenGlow(preferences: preferences)
        overlay.onClose = { [weak self] in self?.dismissCurrent() }
        overlay.onCopy = { [weak self] in self?.copyCurrent() }
    }

    var current: FeedbackSnapshot { snapshot }

    @discardableResult
    func beginSession() -> UInt64 {
        dismissTask?.cancel()
        dismissTask = nil
        generation &+= 1
        stopElapsedUpdates()
        snapshot = FeedbackSnapshot(generation: generation, kind: .hidden, recordingStartedAt: nil, copyText: nil)
        overlay.hide()
        onChange?(snapshot)
        return generation
    }

    func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        stopElapsedUpdates()
        snapshot = FeedbackSnapshot(generation: generation, kind: .hidden, recordingStartedAt: nil, copyText: nil)
        overlay.hide()
        onChange?(snapshot)
    }

    func present(
        _ kind: FeedbackKind,
        copyText: String? = nil,
        generation expected: UInt64? = nil,
        glow event: FeedbackGlowEvent? = nil
    ) {
        let nextGeneration = expected ?? generation
        guard FeedbackState.canPresent(kind, replacing: snapshot.kind,
                                       nextGeneration: nextGeneration,
                                       currentGeneration: snapshot.generation) else { return }
        generation = max(generation, nextGeneration)
        // Results stay in the menu; the overlay never offers a copy action.
        let keptCopy: String? = nil
        _ = copyText
        let startedAt: TimeInterval? = {
            guard kind == .recording else { return nil }
            if snapshot.kind == .recording { return snapshot.recordingStartedAt }
            return ProcessInfo.processInfo.systemUptime
        }()
        snapshot = FeedbackSnapshot(
            generation: nextGeneration,
            kind: kind,
            recordingStartedAt: startedAt,
            copyText: keptCopy
        )
        if kind == .hidden {
            overlay.hide()
        } else {
            overlay.show(snapshot, on: Self.targetScreen())
        }
        onChange?(snapshot)
        scheduleDismiss(for: snapshot)
        scheduleElapsedUpdates()
        if let event { flash(event) }
    }

    func copyCurrent() {
        guard snapshot.allowsCopy, let text = snapshot.copyText else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        _ = pasteboard.setString(text, forType: .string)
    }

    static func targetScreen() -> NSScreen? {
        if let app = NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           let screen = screen(for: app) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func flash(_ event: FeedbackGlowEvent) {
        _ = event
        glow.flash(on: Self.targetScreen())
    }

    private func kindAllowsPreviousCopy(_ kind: FeedbackKind) -> Bool {
        _ = kind
        return false
    }

    private var elapsedTask: Task<Void, Never>?

    private func scheduleElapsedUpdates() {
        elapsedTask?.cancel()
        elapsedTask = nil
        guard snapshot.kind == .recording, let start = snapshot.recordingStartedAt else { return }
        overlay.updateElapsed(FeedbackState.formatElapsed(ProcessInfo.processInfo.systemUptime - start))
        let generation = snapshot.generation
        elapsedTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                guard self.snapshot.generation == generation, self.snapshot.kind == .recording,
                      self.snapshot.recordingStartedAt == start else { return }
                let text = FeedbackState.formatElapsed(ProcessInfo.processInfo.systemUptime - start)
                self.overlay.updateElapsed(text)
                self.overlay.show(self.snapshot, on: Self.targetScreen())
                self.onChange?(self.snapshot)
            }
        }
    }

    private func stopElapsedUpdates() {
        elapsedTask?.cancel()
        elapsedTask = nil
    }

    private func scheduleDismiss(for snapshot: FeedbackSnapshot) {
        dismissTask?.cancel()
        dismissTask = nil
        guard case .auto(let interval) = snapshot.dismissPolicy else { return }
        let generation = snapshot.generation
        let kind = snapshot.kind
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            guard self.snapshot.generation == generation, self.snapshot.kind == kind else { return }
            self.hide()
        }
    }

    private func dismissCurrent() {
        hide()
    }

    private static func screen(for app: NSRunningApplication) -> NSScreen? {
        let options = CGWindowListOption(arrayLiteral: .optionOnScreenOnly, .excludeDesktopElements)
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let pid = Int(app.processIdentifier)
        for window in info {
            guard window[kCGWindowOwnerPID as String] as? Int == pid,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                              width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            if rect.width < 40 || rect.height < 40 { continue }
            if let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) {
                return screen
            }
        }
        return nil
    }

    static func selfCheck() throws {
        var presented: [FeedbackKind] = []
        var generation: UInt64 = 0
        var current = FeedbackKind.hidden
        func show(_ kind: FeedbackKind, gen: UInt64) {
            guard FeedbackState.canPresent(kind, replacing: current, nextGeneration: gen, currentGeneration: generation) else { return }
            generation = max(generation, gen)
            current = kind
            presented.append(kind)
        }
        generation = 1
        current = .hidden
        show(.recording, gen: 1)
        show(.recognizing(sourceTitle: "", uploading: false), gen: 1)
        show(.writing(.submittingPaste), gen: 1)
        show(.pasted, gen: 1)
        show(.cancelled, gen: 1) // same session result may replace a success if user cancelled after? we allow same-gen non-blocking
        generation = 2
        current = .pasted
        show(.pasted, gen: 1)
        guard presented == [
            .recording,
            .recognizing(sourceTitle: "", uploading: false),
            .writing(.submittingPaste),
            .pasted,
            .cancelled,
        ] else {
            throw AudioInputError("Feedback session ordering or generation filtering was incorrect.")
        }
        guard FeedbackState.shouldShowRecordingFeedback(awaitingSecondPress: true) == false else {
            throw AudioInputError("Disambiguation must not start a recording presentation.")
        }
    }
}
