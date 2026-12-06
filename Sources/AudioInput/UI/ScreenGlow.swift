import AppKit

enum ScreenGlowPolicy {
    static let duration: TimeInterval = 0.24
    static let peakAlpha: CGFloat = 0.12
    static let reducedPeakAlpha: CGFloat = 0.06
    static let rateLimit: TimeInterval = 2
    static let edgeWidth: CGFloat = 36

    struct Conditions: Equatable {
        var enabled: Bool
        var reduceMotion: Bool
        var reduceTransparency: Bool
        var fullscreenOrPresentation: Bool
    }

    static func decision(_ conditions: Conditions, lastFlash: TimeInterval?, now: TimeInterval) -> (allow: Bool, alpha: CGFloat) {
        guard conditions.enabled, !conditions.reduceMotion, !conditions.fullscreenOrPresentation else {
            return (false, 0)
        }
        if let lastFlash, now - lastFlash < rateLimit { return (false, 0) }
        return (true, conditions.reduceTransparency ? reducedPeakAlpha : peakAlpha)
    }

    static func selfCheck() throws {
        let enabled = Conditions(enabled: true, reduceMotion: false, reduceTransparency: false, fullscreenOrPresentation: false)
        let allowed = decision(enabled, lastFlash: nil, now: 10)
        guard allowed.allow, allowed.alpha == peakAlpha else {
            throw AudioInputError("An enabled glow should flash once at the default alpha.")
        }
        let limited = decision(enabled, lastFlash: 9, now: 10.5)
        guard !limited.allow else {
            throw AudioInputError("A glow must not repeat inside the rate-limit window.")
        }
        let after = decision(enabled, lastFlash: 8, now: 10.1)
        guard after.allow else {
            throw AudioInputError("A glow should be allowed again after the rate-limit window.")
        }
        for conditions in [
            Conditions(enabled: false, reduceMotion: false, reduceTransparency: false, fullscreenOrPresentation: false),
            Conditions(enabled: true, reduceMotion: true, reduceTransparency: false, fullscreenOrPresentation: false),
            Conditions(enabled: true, reduceMotion: false, reduceTransparency: false, fullscreenOrPresentation: true),
        ] {
            let skipped = decision(conditions, lastFlash: nil, now: 20)
            guard !skipped.allow else {
                throw AudioInputError("Disabled, reduced-motion, or fullscreen conditions must skip the glow.")
            }
        }
        let reduced = decision(
            Conditions(enabled: true, reduceMotion: false, reduceTransparency: true, fullscreenOrPresentation: false),
            lastFlash: nil, now: 30
        )
        guard reduced.allow, reduced.alpha == reducedPeakAlpha else {
            throw AudioInputError("Reduce-transparency should lower the glow alpha instead of relying on color alone.")
        }
    }
}

@MainActor
final class ScreenGlow {
    static let enabledKey = "screenGlowEnabled"

    private var panel: NSPanel?
    private var lastFlash: TimeInterval?
    private let preferences: UserDefaults

    init(preferences: UserDefaults) {
        self.preferences = preferences
    }

    var isEnabled: Bool {
        if preferences.object(forKey: Self.enabledKey) == nil { return true }
        return preferences.bool(forKey: Self.enabledKey)
    }

    func flash(on screen: NSScreen? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let conditions = ScreenGlowPolicy.Conditions(
            enabled: isEnabled,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            fullscreenOrPresentation: Self.isFullscreenOrPresentation(on: screen)
        )
        let result = ScreenGlowPolicy.decision(conditions, lastFlash: lastFlash, now: now)
        guard result.allow, let screen = screen ?? NSScreen.main else { return }
        lastFlash = now
        show(on: screen, peak: result.alpha)
    }

    private func show(on screen: NSScreen, peak: CGFloat) {
        let panel = installedPanel()
        panel.setFrame(screen.frame, display: true)
        panel.ignoresMouseEvents = true
        if let view = panel.contentView as? GlowView {
            Self.prepare(view)
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        Task { @MainActor [weak panel] in
            guard let panel else { return }
            let steps = 6
            let slice = ScreenGlowPolicy.duration / Double(steps * 2)
            for step in 1...steps {
                panel.alphaValue = peak * CGFloat(step) / CGFloat(steps)
                try? await Task.sleep(for: .seconds(slice))
            }
            for step in (0..<steps).reversed() {
                panel.alphaValue = peak * CGFloat(step) / CGFloat(steps)
                try? await Task.sleep(for: .seconds(slice))
            }
            panel.orderOut(nil)
            panel.alphaValue = 0
        }
    }

    private func installedPanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.contentView = GlowView(frame: .zero)
        panel.alphaValue = 0
        self.panel = panel
        return panel
    }

    private static func prepare(_ view: GlowView) {
        view.edgeWidth = ScreenGlowPolicy.edgeWidth
        view.alphaValue = 1
        view.needsDisplay = true
    }

    static func selfCheck() throws {
        let view = GlowView(frame: .zero)
        view.alphaValue = 0
        view.edgeWidth = 0
        prepare(view)
        guard view.alphaValue == 1, view.edgeWidth == ScreenGlowPolicy.edgeWidth else {
            throw AudioInputError("ScreenGlow must keep its content view visible while animating panel alpha.")
        }
    }

    static func isFullscreenOrPresentation(on screen: NSScreen?) -> Bool {
        let options = NSApp.currentSystemPresentationOptions
        if options.contains(.fullScreen) || options.contains(.hideDock) && options.contains(.hideMenuBar) {
            return true
        }
        guard let screen else { return false }
        let visible = screen.visibleFrame
        let frame = screen.frame
        // A nearly full-frame visible area can still be normal; treat an app that
        // occupies the whole screen frame as fullscreen when the menu bar is hidden.
        return visible.height >= frame.height - 1 && visible.width >= frame.width - 1
            && options.contains(.autoHideMenuBar)
    }
}

private final class GlowView: NSView {
    var edgeWidth: CGFloat = ScreenGlowPolicy.edgeWidth

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let bounds = self.bounds
        context.clear(bounds)
        let inset = edgeWidth
        let inner = bounds.insetBy(dx: inset, dy: inset)
        let colors = [
            NSColor.white.withAlphaComponent(1).cgColor,
            NSColor.white.withAlphaComponent(0).cgColor,
        ]
        // Four edge gradients, no full-screen fill and no repeated flashing here.
        drawEdge(context: context, start: CGPoint(x: bounds.midX, y: bounds.maxY),
                 end: CGPoint(x: bounds.midX, y: bounds.maxY - inset),
                 clip: NSRect(x: bounds.minX, y: bounds.maxY - inset, width: bounds.width, height: inset),
                 colors: colors)
        drawEdge(context: context, start: CGPoint(x: bounds.midX, y: bounds.minY),
                 end: CGPoint(x: bounds.midX, y: bounds.minY + inset),
                 clip: NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: inset),
                 colors: colors)
        drawEdge(context: context, start: CGPoint(x: bounds.minX, y: bounds.midY),
                 end: CGPoint(x: bounds.minX + inset, y: bounds.midY),
                 clip: NSRect(x: bounds.minX, y: bounds.minY, width: inset, height: bounds.height),
                 colors: colors)
        drawEdge(context: context, start: CGPoint(x: bounds.maxX, y: bounds.midY),
                 end: CGPoint(x: bounds.maxX - inset, y: bounds.midY),
                 clip: NSRect(x: bounds.maxX - inset, y: bounds.minY, width: inset, height: bounds.height),
                 colors: colors)
        _ = inner
    }

    private func drawEdge(context: CGContext, start: CGPoint, end: CGPoint, clip: NSRect, colors: [CGColor]) {
        context.saveGState()
        context.clip(to: clip)
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: start, end: end, options: [])
        }
        context.restoreGState()
    }
}
