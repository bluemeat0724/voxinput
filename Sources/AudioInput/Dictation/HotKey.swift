import AppKit
import Carbon

@MainActor
final class HotKey {
    private var handler: EventHandlerRef?
    private var key: EventHotKeyRef?
    private var escape: EventHotKeyRef?
    private var isDown = false
    private var keyID: UInt32 = 0
    private var combination: (code: UInt32, modifiers: UInt32)?
    private var rewriteKey: EventHotKeyRef?
    private var rewriteKeyID: UInt32 = 0
    private var rewriteCombination: (code: UInt32, modifiers: UInt32)?
    private var commandTap: CFMachPort?
    private var commandSource: CFRunLoopSource?
    private var commandSide: CommandGesture.Side?
    private var rewriteCommandSide: CommandGesture.Side?
    private var commandGesture = CommandGesture()
    private var rewriteDoubleTap = DoubleTapGesture()
    private var rewriteTapPressedAt: TimeInterval?
    private var holdDelay: Task<Void, Never>?
    private var holdGeneration: UInt64 = 0
    private var commandRecording = false
    private let sleep: (Duration) async throws -> Void
    private let now: () -> TimeInterval
    var holdCommand = false
    var commandAllowed: () -> Bool = { true }
    var rewriteAllowed: () -> Bool = { true }
    private(set) var name = ""
    private(set) var rewriteName = ""
    private let changed: (Bool) -> Void
    private let cancel: () -> Void
    private let interruptRecording: () -> Void
    private let rewriteTriggered: () -> Void
    private static let signature: OSType = 0x41756449
    private static let modifiers: [(name: String, flag: NSEvent.ModifierFlags, carbon: Int, symbol: String, label: String)] = [
        ("ctrl", .control, controlKey, "⌃", "Control"), ("opt", .option, optionKey, "⌥", "Option"),
        ("shift", .shift, shiftKey, "⇧", "Shift"), ("cmd", .command, cmdKey, "⌘", "Command"),
    ]
    private static let keyCodes: [String: Int] = [
        "space": kVK_Space, "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C,
        "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
        "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K,
        "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S,
        "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W,
        "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
        "8": kVK_ANSI_8, "9": kVK_ANSI_9,
    ]

    static func capturedName(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> String? {
        let held = modifiers.filter { flags.contains($0.flag) }
        guard !held.isEmpty, let key = keyCodes.first(where: { $0.value == Int(keyCode) })?.key else { return nil }
        return (held.map(\.name) + [key]).joined(separator: "+")
    }

    static func displayName(_ name: String, spoken: Bool = false) -> String {
        displayText(name, spoken: spoken).string
    }

    static func displayText(_ name: String, spoken: Bool = false) -> InterfaceText {
        if let side = CommandGesture.Side(rawValue: name) { return side.label }
        let parts = name.split(separator: "+")
        guard let key = parts.last, let code = keyCodes[String(key)] else { return "未设置" }
        let held = modifiers.filter { parts.dropLast().contains(Substring($0.name)) }
        let letter: InterfaceText = key == "space" ? "空格" : .verbatim(keyLabel(UInt16(code)) ?? key.uppercased())
        let prefix = held.map { spoken ? $0.label : $0.symbol }.joined(separator: spoken ? " + " : "")
        return "\(prefix)\(spoken && !prefix.isEmpty ? " + " : "")\(letter)"
    }

    private static func keyLabel(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var state: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self),
                                    code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &state,
                                    characters.count, &length, &characters)
        guard result == noErr, length > 0 else { return nil }
        return String(decoding: characters.prefix(length), as: UTF16.self).uppercased()
    }

    init(changed: @escaping (Bool) -> Void, cancel: @escaping () -> Void,
         interruptRecording: @escaping () -> Void,
         rewriteTriggered: @escaping () -> Void = {}) throws {
        self.changed = changed
        self.cancel = cancel
        self.interruptRecording = interruptRecording
        self.rewriteTriggered = rewriteTriggered
        self.sleep = { try await Task.sleep(for: $0) }
        self.now = { ProcessInfo.processInfo.systemUptime }
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { hotKey.handle(event) }
        }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw AudioInputError("无法初始化全局快捷键（\(status)）。") }
    }

    init(testingSide: CommandGesture.Side?, rewriteSide: CommandGesture.Side? = nil,
         holdCommand: Bool = false,
         changed: @escaping (Bool) -> Void = { _ in },
         interruptRecording: @escaping () -> Void = {},
         rewriteTriggered: @escaping () -> Void = {},
         sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.changed = changed
        self.cancel = {}
        self.interruptRecording = interruptRecording
        self.rewriteTriggered = rewriteTriggered
        self.sleep = sleep
        self.now = now
        self.commandSide = testingSide
        self.rewriteCommandSide = rewriteSide
        self.holdCommand = holdCommand
        self.name = testingSide?.rawValue ?? ""
        self.rewriteName = rewriteSide?.rawValue ?? ""
    }

    private static func parseCombination(_ shortcut: String) throws -> (code: UInt32, modifiers: UInt32, normalized: String) {
        let parts = shortcut.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let held = Self.modifiers.filter { parts.dropLast().contains($0.name) }
        guard parts.count > 1, let last = parts.last, let code = Self.keyCodes[last],
              Set(parts.dropLast()).count == parts.count - 1,
              held.count == parts.count - 1 else {
            throw AudioInputError("请按住至少一个修饰键，再按字母、数字或空格。")
        }
        let normalized = (held.map(\.name) + [last]).joined(separator: "+")
        return (UInt32(code), UInt32(held.reduce(0) { $0 | $1.carbon }), normalized)
    }

    static func canonicalName(_ shortcut: String) -> String? {
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let side = CommandGesture.Side(rawValue: trimmed) { return side.rawValue }
        return try? parseCombination(trimmed).normalized
    }

    func setShortcut(_ shortcut: String, requestPermission: Bool = false) throws {
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let side = CommandGesture.Side(rawValue: trimmed) {
            guard side.rawValue != rewriteName else {
                throw AudioInputError("该快捷键已被「双击改写」占用。请换一组快捷键。")
            }
            try setCommandShortcut(side, requestPermission: requestPermission)
            return
        }
        let (codeValue, modifiers, normalized) = try Self.parseCombination(trimmed)
        guard normalized != rewriteName else {
            throw AudioInputError("该快捷键已被「双击改写」占用。请换一组快捷键。")
        }
        if combination?.code == codeValue, combination?.modifiers == modifiers { return }

        let nextID = keyID == 1 ? UInt32(3) : 1
        var replacement: EventHotKeyRef?
        let registered = RegisterEventHotKey(codeValue, modifiers,
            EventHotKeyID(signature: Self.signature, id: nextID),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &replacement)
        guard registered == noErr else {
            if registered == eventHotKeyExistsErr {
                throw AudioInputError("该快捷键已被占用。请按另一组快捷键。")
            }
            throw AudioInputError("无法使用该快捷键（\(registered)）。请按另一组快捷键。")
        }
        if let key { UnregisterEventHotKey(key) }
        commandSide = nil
        resetDictationCommandGesture()
        updateCommandTapLifecycle()
        key = replacement
        keyID = nextID
        combination = (codeValue, modifiers)
        isDown = false
        name = normalized
    }

    func setRewriteShortcut(_ shortcut: String?, requestPermission: Bool = false) throws {
        guard let shortcut, !shortcut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearRewriteShortcut()
            return
        }
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let side = CommandGesture.Side(rawValue: trimmed) {
            guard side.rawValue != name else {
                throw AudioInputError("该快捷键已被听写占用。请换一组快捷键。")
            }
            try ensureCommandTap(requestPermission: requestPermission)
            if let rewriteKey { UnregisterEventHotKey(rewriteKey) }
            rewriteKey = nil
            rewriteCombination = nil
            rewriteCommandSide = side
            rewriteDoubleTap.reset()
            rewriteTapPressedAt = nil
            rewriteName = side.rawValue
            return
        }
        let (codeValue, modifiers, normalized) = try Self.parseCombination(trimmed)
        guard normalized != name else {
            throw AudioInputError("该快捷键已被听写占用。请换一组快捷键。")
        }
        if rewriteCombination?.code == codeValue, rewriteCombination?.modifiers == modifiers { return }

        let nextID = rewriteKeyID == 4 ? UInt32(5) : 4
        var replacement: EventHotKeyRef?
        let registered = RegisterEventHotKey(codeValue, modifiers,
            EventHotKeyID(signature: Self.signature, id: nextID),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &replacement)
        guard registered == noErr else {
            if registered == eventHotKeyExistsErr {
                throw AudioInputError("该快捷键已被占用。请按另一组快捷键。")
            }
            throw AudioInputError("无法使用该快捷键（\(registered)）。请按另一组快捷键。")
        }
        if let rewriteKey { UnregisterEventHotKey(rewriteKey) }
        rewriteCommandSide = nil
        rewriteDoubleTap.reset()
        rewriteTapPressedAt = nil
        updateCommandTapLifecycle()
        rewriteKey = replacement
        rewriteKeyID = nextID
        rewriteCombination = (codeValue, modifiers)
        rewriteName = normalized
    }

    private func clearRewriteShortcut() {
        if let rewriteKey { UnregisterEventHotKey(rewriteKey) }
        rewriteKey = nil
        rewriteCombination = nil
        rewriteCommandSide = nil
        rewriteDoubleTap.reset()
        rewriteTapPressedAt = nil
        rewriteName = ""
        updateCommandTapLifecycle()
    }

    func setCancelEnabled(_ enabled: Bool) -> OSStatus {
        if enabled, escape == nil {
            return RegisterEventHotKey(UInt32(kVK_Escape), 0,
                EventHotKeyID(signature: Self.signature, id: 2),
                GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &escape)
        }
        if !enabled, let escape {
            UnregisterEventHotKey(escape)
            self.escape = nil
        }
        return noErr
    }

    func invalidate() {
        _ = setCancelEnabled(false)
        clearRewriteShortcut()
        commandSide = nil
        removeCommandTap()
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, id.signature == Self.signature else { return OSStatus(eventNotHandledErr) }
        let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        if id.id == 2 {
            if pressed {
                resetCommandGesture()
                cancel()
            }
        } else if id.id == keyID, combination != nil, pressed != isDown {
            isDown = pressed
            rewriteDoubleTap.reset()
            rewriteTapPressedAt = nil
            changed(pressed)
        } else if id.id == rewriteKeyID, rewriteCombination != nil {
            handleRewriteKey(pressed: pressed)
        }
        return noErr
    }

    private func handleRewriteKey(pressed: Bool) {
        guard rewriteAllowed() else {
            rewriteTapPressedAt = nil
            rewriteDoubleTap.reset()
            return
        }
        if pressed {
            if rewriteTapPressedAt == nil { rewriteTapPressedAt = now() }
        } else if let start = rewriteTapPressedAt {
            rewriteTapPressedAt = nil
            let end = now()
            if rewriteDoubleTap.registerTap(at: end, holdDuration: end - start) { rewriteTriggered() }
        }
    }

    private func ensureCommandTap(requestPermission: Bool) throws {
        guard commandTap == nil else { return }
        let events: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown,
                                     .otherMouseDown, .scrollWheel]
        let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: mask, callback: {
            _, type, event, context in
            if let context {
                let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    hotKey.handleCommandEvent(type, event: event)
                }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            if requestPermission && !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
            throw AudioInputError("请在「系统设置 → 隐私与安全性 → 输入监控」允许 VoxInput，然后重试。")
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            throw AudioInputError("无法启用 Command 快捷键。请重试。")
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        commandTap = tap
        commandSource = source
    }

    private func setCommandShortcut(_ side: CommandGesture.Side, requestPermission: Bool) throws {
        try ensureCommandTap(requestPermission: requestPermission)
        resetDictationCommandGesture()
        if let key { UnregisterEventHotKey(key) }
        key = nil
        combination = nil
        isDown = false
        commandSide = side
        name = side.rawValue
    }

    private func handleCommandEvent(_ type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            interruptCommandGesture()
            if let commandTap { CGEvent.tapEnable(tap: commandTap, enable: true) }
            return
        }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        if type == .flagsChanged {
            handleCommandFlagsChanged(keyCode: keyCode, flags: flags)
        } else if type == .keyDown, rewriteCombination?.code == UInt32(keyCode),
                  Self.capturedName(keyCode: keyCode, flags: flags) == rewriteName {
            // Carbon delivers this same key separately. Only interrupt the standalone Command gesture.
            commandGesture.reset()
            interruptDictationCommandGesture()
        } else {
            interruptCommandGesture()
        }
    }

    func handleCommandFlagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        let previous = commandGesture.pending
        let released = commandGesture.flagsChanged(keyCode: keyCode, flags: flags)

        if let side = commandSide {
            if !commandAllowed() {
                if previous == side || commandGesture.pending == side || released == side || holdDelay != nil || commandRecording {
                    interruptDictationCommandGesture()
                }
            } else if released == side {
                cancelHoldDelay()
                if commandRecording {
                    commandRecording = false
                    changed(false)
                } else if !holdCommand {
                    changed(true)
                    changed(false)
                }
            } else if previous == side && commandGesture.pending != side {
                interruptDictationCommandGesture()
            } else if previous != side && commandGesture.pending == side && holdCommand {
                // Let ordinary Command combinations pass before opening the microphone.
                cancelHoldDelay()
                let generation = holdGeneration
                let sleep = self.sleep
                holdDelay = Task { [weak self] in
                    do { try await sleep(.milliseconds(200)) }
                    catch { return }
                    guard let self, !Task.isCancelled, self.holdGeneration == generation,
                          self.holdCommand, self.commandSide == side, self.commandGesture.pending == side,
                          self.commandAllowed() else { return }
                    self.holdDelay = nil
                    self.commandRecording = true
                    self.changed(true)
                }
            }
        }

        if let rewriteSide = rewriteCommandSide {
            if !rewriteAllowed() {
                rewriteDoubleTap.reset()
                rewriteTapPressedAt = nil
            } else if released == rewriteSide {
                handleRewriteKey(pressed: false)
            } else if previous == rewriteSide && commandGesture.pending != rewriteSide {
                rewriteTapPressedAt = nil
                rewriteDoubleTap.reset()
            } else if previous != rewriteSide && commandGesture.pending == rewriteSide {
                handleRewriteKey(pressed: true)
            } else if released != nil && released != rewriteSide {
                rewriteTapPressedAt = nil
                rewriteDoubleTap.reset()
            }
        }
    }

    private func cancelHoldDelay() {
        holdGeneration &+= 1
        holdDelay?.cancel()
        holdDelay = nil
    }

    private func resetDictationCommandGesture() {
        cancelHoldDelay()
        commandRecording = false
    }

    private func interruptDictationCommandGesture() {
        let wasRecording = commandRecording
        resetDictationCommandGesture()
        if wasRecording { interruptRecording() }
    }

    func resetCommandGesture() {
        commandGesture.reset()
        resetDictationCommandGesture()
        rewriteDoubleTap.reset()
        rewriteTapPressedAt = nil
    }

    func interruptCommandGesture() {
        let wasRecording = commandRecording
        resetCommandGesture()
        if wasRecording { interruptRecording() }
    }

    private func updateCommandTapLifecycle() {
        guard commandSide == nil, rewriteCommandSide == nil else { return }
        removeCommandTap()
    }

    private func removeCommandTap() {
        resetCommandGesture()
        if let commandSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), commandSource, .commonModes) }
        if let commandTap { CFMachPortInvalidate(commandTap) }
        commandSource = nil
        commandTap = nil
        commandSide = nil
        rewriteCommandSide = nil
    }

    static func selfCheck() async throws {
        let leftDown = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x08)
        let leftKey = CommandGesture.Side.left.keyCode

        // A Command event tap must let Carbon count complete combination presses exactly once.
        do {
            var time = 0.0
            var rewrites = 0
            var dictation: [Bool] = []
            let hotKey = HotKey(testingSide: .left, holdCommand: false, changed: { dictation.append($0) },
                                rewriteTriggered: { rewrites += 1 }, now: { time })
            hotKey.rewriteName = "cmd+r"
            hotKey.rewriteCombination = (UInt32(kVK_ANSI_R), UInt32(cmdKey))
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_R), keyDown: true) else {
                throw AudioInputError("Cannot create the local shortcut fixture.")
            }
            key.flags = .maskCommand
            for duration in [0.6, 0.05, 0.05] {
                hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
                hotKey.handleCommandEvent(.keyDown, event: key)
                hotKey.handleRewriteKey(pressed: true)
                time += duration
                hotKey.handleRewriteKey(pressed: true)
                guard rewrites == 0 else { throw AudioInputError("Auto-repeat triggered a rewrite.") }
                hotKey.handleRewriteKey(pressed: false)
                hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
                time += 0.1
            }
            guard rewrites == 1, dictation.isEmpty else {
                throw AudioInputError("Two combination taps must trigger only rewrite.")
            }
        }

        // 1. Threshold release race: sleep returns normally right as the key is released.
        do {
            var events: [Bool] = []
            let (sleeps, yieldSleep) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let hotKey = HotKey(testingSide: .left, holdCommand: true, changed: { events.append($0) },
                                interruptRecording: {}, sleep: { _ in
                await withCheckedContinuation { yieldSleep.yield($0) }
            })
            var sleepIterator = sleeps.makeAsyncIterator()
            hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
            guard let pendingTask = hotKey.holdDelay, let wakeup = await sleepIterator.next() else {
                throw AudioInputError("HotKey hold-delay task did not start.")
            }
            wakeup.resume()
            hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
            await pendingTask.value
            guard events.isEmpty, !hotKey.commandRecording else {
                throw AudioInputError("Released Command hold-delay task must not start recording.")
            }
        }

        // 2. Interruption race: sleep returns normally right as another event interrupts the hold.
        do {
            var events: [Bool] = []
            var interrupted = 0
            let (sleeps, yieldSleep) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let hotKey = HotKey(testingSide: .left, holdCommand: true, changed: { events.append($0) },
                                interruptRecording: { interrupted += 1 }, sleep: { _ in
                await withCheckedContinuation { yieldSleep.yield($0) }
            })
            var sleepIterator = sleeps.makeAsyncIterator()
            hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
            guard let pendingTask = hotKey.holdDelay, let wakeup = await sleepIterator.next() else {
                throw AudioInputError("HotKey hold-delay task did not start for interruption check.")
            }
            wakeup.resume()
            hotKey.interruptCommandGesture()
            await pendingTask.value
            guard events.isEmpty, interrupted == 0, !hotKey.commandRecording else {
                throw AudioInputError("Interrupted Command hold-delay task must not start recording.")
            }
        }

        // 3. Mode switched off before sleep returns, and normal hold start/stop.
        do {
            var events: [Bool] = []
            let (sleeps, yieldSleep) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
            let hotKey = HotKey(testingSide: .left, holdCommand: true, changed: { events.append($0) },
                                interruptRecording: {}, sleep: { _ in
                await withCheckedContinuation { yieldSleep.yield($0) }
            })
            var sleepIterator = sleeps.makeAsyncIterator()
            hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
            guard let disabledTask = hotKey.holdDelay, let firstWakeup = await sleepIterator.next() else {
                throw AudioInputError("HotKey hold-delay task did not start for mode check.")
            }
            hotKey.holdCommand = false
            firstWakeup.resume()
            await disabledTask.value
            guard events.isEmpty, !hotKey.commandRecording else {
                throw AudioInputError("Hold-delay task must not start recording after hold mode is disabled.")
            }
            hotKey.resetCommandGesture()

            hotKey.holdCommand = true
            hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: leftDown)
            guard let activeTask = hotKey.holdDelay, let secondWakeup = await sleepIterator.next() else {
                throw AudioInputError("HotKey hold-delay task did not start for active hold check.")
            }
            secondWakeup.resume()
            await activeTask.value
            guard events == [true], hotKey.commandRecording else {
                throw AudioInputError("Active Command hold did not start recording.")
            }
            hotKey.handleCommandFlagsChanged(keyCode: leftKey, flags: [])
            guard events == [true, false], !hotKey.commandRecording else {
                throw AudioInputError("Releasing an active Command hold did not stop recording.")
            }
        }
    }
}
