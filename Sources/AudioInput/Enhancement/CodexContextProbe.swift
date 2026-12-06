#if VOXINPUT_DEV
import AppKit
@preconcurrency import ApplicationServices
import Carbon
import Darwin
import Foundation

private struct ProbeError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

private func report(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

private struct CodexLink {
    let threadId: String
    let isLocal: Bool

    init?(_ text: String) {
        guard let url = URLComponents(string: text),
              url.scheme == "codex", url.host == "threads", url.port == nil, url.user == nil,
              url.path.hasPrefix("/"), UUID(uuidString: String(url.path.dropFirst())) != nil else {
            return nil
        }
        threadId = String(url.path.dropFirst()).lowercased()
        isLocal = !(url.queryItems ?? []).contains {
            ($0.name == "hostId" && $0.value != "local") || $0.name == "ephemeral"
        }
    }
}

@MainActor
private struct CodexFocus {
    private let pid: pid_t
    private let app: AXUIElement
    private let window: AXUIElement
    private let field: AXUIElement
    let executable: URL

    // ponytail: names are from the current desktop release; add a stable AX identifier if Codex exposes one.
    private static let composerNames: Set<String> = [
        "Work with Codex", "和 Codex 一起工作", "與 Codex 協作",
        "Describe your task to generate a plan...", "描述你的任务以生成套餐…",
        "描述你的任務以產生方案…", "描述你的任務以生成計劃...",
    ]

    init() throws {
        guard AXIsProcessTrusted() else { throw ProbeError("请在系统设置的「辅助功能」中允许测试程序。") }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.bundleIdentifier == "com.openai.codex", let bundle = frontmost.bundleURL else {
            throw ProbeError("请切换到 Codex 桌面版的会话输入框。")
        }
        let app = AXUIElementCreateApplication(frontmost.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        _ = Self.attribute(kAXRoleAttribute, of: app)
        if Self.element(kAXFocusedUIElementAttribute, of: app) == nil {
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let window = Self.element(kAXFocusedWindowAttribute, of: app),
              let field = Self.focusedField(of: app) else {
            throw ProbeError("Codex 未提供当前窗口或焦点的辅助功能信息，请重试。")
        }
        guard let role = Self.attribute(kAXRoleAttribute, of: field) as? String,
              [kAXTextAreaRole, kAXTextFieldRole].contains(role),
              (Self.attribute(kAXEnabledAttribute, of: field) as? Bool) != false,
              [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute].contains(where: { name in
                  guard let label = Self.attribute(name, of: field) as? String else { return false }
                  return Self.composerNames.contains(label)
              }) else {
            throw ProbeError("无法确认焦点是已有 Codex 会话的输入框。")
        }
        pid = frontmost.processIdentifier
        self.app = app
        self.window = window
        self.field = field
        executable = bundle.appendingPathComponent("Contents/Resources/codex-cli/bin/codex")
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ name: String, of parent: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, of: parent), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func focusedField(of app: AXUIElement) -> AXUIElement? {
        guard let focus = element(kAXFocusedUIElementAttribute, of: app) else { return nil }
        return element("AXEditableAncestor", of: focus) ?? focus
    }

    private func stillFocused() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let currentWindow = Self.element(kAXFocusedWindowAttribute, of: app),
              let currentField = Self.focusedField(of: app) else { return false }
        return CFEqual(window, currentWindow) && CFEqual(field, currentField)
    }

    func copyThreadId() async throws -> String {
        guard stillFocused() else { throw ProbeError("Codex 焦点已变化，请在目标会话重试。") }
        guard CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_L), keyDown: false) else {
            throw ProbeError("无法触发 Codex 的复制会话链接快捷键，请检查辅助功能权限。")
        }
        let clipboard = NSPasteboard.general
        if #available(macOS 15.4, *), clipboard.accessBehavior == .alwaysDeny {
            throw ProbeError("测试程序的剪贴板读取权限已关闭。")
        }
        let before = clipboard.changeCount
        let snapshot = try (clipboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type), copy.setData(data, forType: type) else {
                    throw ProbeError("无法保存剪贴板的原有内容。")
                }
            }
            return copy
        }
        guard stillFocused(), clipboard.changeCount == before else {
            throw ProbeError("Codex 焦点或剪贴板已变化，请重试。")
        }
        down.flags = [.maskCommand, .maskAlternate]
        up.flags = down.flags
        down.postToPid(pid)
        up.postToPid(pid)

        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            let changed = clipboard.changeCount
            if changed != before, let items = clipboard.pasteboardItems, !items.isEmpty {
                guard items.count == 1, let text = items[0].string(forType: .string), let link = CodexLink(text) else {
                    throw ProbeError("剪贴板的新内容不是 Codex 会话链接。")
                }
                let focused = stillFocused()
                guard clipboard.changeCount == changed else {
                    throw ProbeError("检测到另一次剪贴板写入，请重试。")
                }
                clipboard.clearContents()
                guard snapshot.isEmpty || clipboard.writeObjects(snapshot) else {
                    throw ProbeError("无法恢复剪贴板的原有内容。")
                }
                guard focused else { throw ProbeError("复制链接时 Codex 焦点已变化，请重试。") }
                guard link.isLocal else { throw ProbeError("当前会话没有可读取的本机历史。") }
                return link.threadId
            }
            try await Task.sleep(for: .milliseconds(25))
        } while ContinuousClock.now < deadline
        throw ProbeError("未取得新会话链接，请检查 Codex 的 ⌘⌥L 快捷键。")
    }
}

private enum Context {
    struct Message {
        enum Role: String { case user, assistant }

        let role: Role
        let text: String
    }

    static func read(_ threadId: String, using executable: URL) throws -> String {
        let server = try AppServer(executable: executable)
        return try recentText { cursor in
            var parameters: [String: Any] = [
                "threadId": threadId, "limit": 3, "sortDirection": "desc", "itemsView": "full",
            ]
            if let cursor { parameters["cursor"] = cursor }
            return try server.request("thread/turns/list", parameters)
        }
    }

    static func recentText(fetch: (String?) throws -> TurnPage) throws -> String {
        var cursor: String?
        var seenCursors: Set<String> = []
        var turns: [[Message]] = []
        repeat {
            let page = try fetch(cursor)
            turns.append(contentsOf: page.data.lazy
                .filter { $0.status == "completed" }.prefix(3 - turns.count).map(\.messages))
            if turns.count == 3 { break }
            if let next = page.nextCursor, !seenCursors.insert(next).inserted {
                throw ProbeError("App Server 返回了重复的历史分页游标。")
            }
            cursor = page.nextCursor
        } while cursor != nil
        var text = ""
        for message in turns.reversed().joined() {
            text += "\(message.role.rawValue):\(message.text)"
            if message.text.utf8.last != 0x0A { text += "\n" }
        }
        return text
    }
}

private struct TurnPage: Decodable {
    struct StoredTurn: Decodable {
        let status: String
        let items: [Item]

        var messages: [Context.Message] {
            var messages: [Context.Message] = []
            var hasFinalAnswer = false
            var lastPlan: (position: Int, text: String)?
            var lastWithoutPhase: (position: Int, text: String)?
            for item in items {
                switch item {
                case .user(let parts):
                    messages.append(contentsOf: parts.map { .init(role: .user, text: $0) })
                case .agent(let text, "final_answer"):
                    hasFinalAnswer = true
                    messages.append(.init(role: .assistant, text: text))
                case .agent(let text, nil): lastWithoutPhase = (messages.count, text)
                case .plan(let text): lastPlan = (messages.count, text)
                default: break
                }
            }
            if !hasFinalAnswer, let reply = lastPlan ?? lastWithoutPhase {
                messages.insert(.init(role: .assistant, text: reply.text), at: reply.position)
            }
            return messages
        }
    }

    enum Item: Decodable {
        case user([String])
        case agent(String, String?)
        case plan(String)
        case other

        private enum CodingKeys: String, CodingKey { case type, content, text, phase }
        private struct Input: Decodable {
            let type: String
            let text: String?
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            switch try fields.decode(String.self, forKey: .type) {
            case "userMessage":
                let parts = try fields.decode([Input].self, forKey: .content)
                self = .user(parts.filter { $0.type == "text" }.compactMap(\.text))
            case "agentMessage":
                self = .agent(try fields.decode(String.self, forKey: .text),
                              try fields.decodeIfPresent(String.self, forKey: .phase))
            case "plan":
                self = .plan(try fields.decode(String.self, forKey: .text))
            default:
                self = .other
            }
        }
    }

    let data: [StoredTurn]
    let nextCursor: String?
}

private final class AppServer {
    private struct Initialized: Decodable {}
    private struct ReplyID: Decodable { let id: Int }
    private struct Reply<Result: Decodable>: Decodable {
        struct Failure: Decodable { let code: Int }
        let result: Result?
        let error: Failure?
    }

    private static let lineLimit = 4 * 1024 * 1024
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private let deadline = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
    private var incoming = Data()
    private var readBuffer = [UInt8](repeating: 0, count: 65_536)
    private var nextId = 0

    init(executable: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ProbeError("Codex 应用内找不到 App Server 的可执行文件。")
        }
        let stdin = Pipe()
        let stdout = Pipe()
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { throw ProbeError("无法启动 Codex App Server。") }
        let _: Initialized = try request("initialize", ["clientInfo": ["name": "voxinput-context-probe", "version": "0.1.0"]])
        try send(["method": "initialized"])
    }

    deinit {
        try? input.close()
        if process.isRunning { process.terminate() }
    }

    func request<Result: Decodable>(_ method: String, _ params: [String: Any]) throws -> Result {
        nextId += 1
        try send(["id": nextId, "method": method, "params": params])
        let decoder = JSONDecoder()
        while true {
            let line = try readLine()
            guard (try? decoder.decode(ReplyID.self, from: line))?.id == nextId else { continue }
            let reply = try decoder.decode(Reply<Result>.self, from: line)
            if let result = reply.result { return result }
            throw ProbeError("App Server 的 \(method) 请求失败（\(reply.error?.code.description ?? "缺少结果")）。")
        }
    }

    private func send(_ message: [String: Any]) throws {
        try input.write(contentsOf: JSONSerialization.data(withJSONObject: message) + Data([10]))
    }

    private func readLine() throws -> Data {
        var scanned = incoming.startIndex
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw ProbeError("读取 Codex App Server 历史超时。") }
            if let end = incoming[scanned...].firstIndex(of: 10) {
                let line = Data(incoming[..<end])
                incoming.removeSubrange(incoming.startIndex...end)
                guard line.count <= Self.lineLimit else {
                    throw ProbeError("Codex App Server 返回了过长的响应行。")
                }
                return line
            }
            guard incoming.count <= Self.lineLimit else {
                throw ProbeError("Codex App Server 返回了过长的响应行。")
            }
            scanned = incoming.endIndex
            var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32((deadline - now + 999_999) / 1_000_000))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { throw ProbeError("读取 Codex App Server 历史超时。") }
            guard ready > 0 else { throw ProbeError("无法读取 Codex App Server 的响应。") }
            let count = Darwin.read(descriptor.fd, &readBuffer, readBuffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw ProbeError("Codex App Server 在响应之前退出。") }
            incoming.append(contentsOf: readBuffer.prefix(count))
        }
    }
}

@MainActor
private final class Probe {
    private static let signature: OSType = 0x43747850
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var pending: CodexFocus?
    private var pressed = false
    private var busy = false

    func run() throws {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let target = GetApplicationEventTarget()
        let installed = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let probe = Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { probe.handle(event) }
        }, events.count, events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { throw ProbeError("无法监听测试快捷键（\(installed)）。") }
        defer {
            if let key { UnregisterEventHotKey(key) }
            if let handler { RemoveEventHandler(handler) }
        }
        let registered = RegisterEventHotKey(UInt32(kVK_ANSI_J), UInt32(controlKey | optionKey | cmdKey),
            EventHotKeyID(signature: Self.signature, id: 1), target, OptionBits(kEventHotKeyExclusive), &key)
        guard registered == noErr else { throw ProbeError("无法注册 ⌃⌥⌘J（\(registered)）。") }
        if !AXIsProcessTrusted() {
            report("请在系统设置的「辅助功能」中允许 \(Bundle.main.bundleURL.path)。")
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        report("在 Codex 会话输入框按 ⌃⌥⌘J。终端将输出最近三轮已完成的对话。按 Ctrl+C 退出。")
        application.run()
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, id.signature == Self.signature else { return OSStatus(eventNotHandledErr) }
        if GetEventKind(event) == UInt32(kEventHotKeyPressed) {
            guard !pressed, !busy else { return noErr }
            pressed = true
            do { pending = try CodexFocus() }
            catch { report(error.localizedDescription) }
        } else {
            pressed = false
            guard let focus = pending else { return noErr }
            pending = nil
            busy = true
            Task {
                defer { busy = false }
                do {
                    let id = try await focus.copyThreadId()
                    let executable = focus.executable
                    let context = try await Task.detached { try Context.read(id, using: executable) }.value
                    guard !context.isEmpty else {
                        report("当前会话暂无已完成的文字对话。")
                        return
                    }
                    try FileHandle.standardOutput.write(contentsOf: Data(context.utf8))
                } catch {
                    report(error.localizedDescription)
                }
            }
        }
        return noErr
    }
}

enum CodexContextProbe {
    @MainActor
    static func run(_ arguments: [String]) {
        signal(SIGPIPE, SIG_IGN)
        do {
            switch arguments {
            case []: try Probe().run()
            case ["--self-check"]: try selfCheck()
            default: throw ProbeError("用法：sh scripts/codex-context-probe/run.sh [--self-check]")
            }
        } catch {
            report(error.localizedDescription)
            exit(EXIT_FAILURE)
        }
    }

    private static func selfCheck() throws {
        let decoder = JSONDecoder()
        let first = try decoder.decode(TurnPage.self, from: Data(#"""
        {"data":[
          {"id":"active","status":"inProgress","items":[]},
          {"id":"third","status":"completed","items":[
            {"type":"userMessage","content":[{"type":"text","text":"  中文\n\n"},{"type":"image","url":"attachment"}]},
            {"type":"agentMessage","phase":"commentary","text":"checking"},
            {"type":"commandExecution","content":{"other":"ignored"}},
            {"type":"agentMessage","phase":"final_answer","text":"```swift\nprint(1)\n```\n"},
            {"type":"userMessage","content":[{"type":"text","text":"Please implement the plan.\n"}]},
            {"type":"agentMessage","phase":"final_answer","text":"Implemented.\n"}
          ]},
          {"id":"aborted","status":"interrupted","items":[]}
        ],"nextCursor":"older"}
        """#.utf8))
        let older = try decoder.decode(TurnPage.self, from: Data(#"""
        {"data":[
          {"id":"second","status":"completed","items":[
            {"type":"agentMessage","text":"old reply"},
            {"type":"userMessage","content":[{"type":"text","text":"follow-up\r\n"}]}
          ]},
          {"id":"first","status":"completed","items":[{"type":"plan","text":"# Plan\n"}]},
          {"id":"extra","status":"completed","items":[]}
        ],"nextCursor":"unused"}
        """#.utf8))
        let context = try Context.recentText { cursor in
            switch cursor {
            case nil: return first
            case "older": return older
            default: throw ProbeError("分页应在取满三轮后结束。")
            }
        }
        let expected = [
            "assistant:# Plan\n",
            "assistant:old reply\n",
            "user:follow-up\r\n",
            "user:  中文\n\n",
            "assistant:```swift\nprint(1)\n```\n",
            "user:Please implement the plan.\n",
            "assistant:Implemented.\n",
        ].joined()
        let uuid = "01234567-89ab-cdef-0123-456789abcdef"
        guard CodexLink("codex://threads/\(uuid)?hostId=local")?.threadId == uuid,
              CodexLink("codex://threads/\(uuid)?hostId=remote")?.isLocal == false,
              CodexLink("codex://threads/new") == nil,
              context.utf8.elementsEqual(expected.utf8) else {
            throw ProbeError("会话链接或最近三轮原文自检失败。")
        }
        // Multi-page cursor cycle detection (a -> b -> a).
        var cycleSteps = 0
        do {
            _ = try Context.recentText { cursor in
                cycleSteps += 1
                guard cycleSteps <= 5 else { throw ProbeError("多页游标环路未能及时终止。") }
                let next = switch cursor {
                case nil: "page-a"
                case "page-a": "page-b"
                default: "page-a"
                }
                return TurnPage(data: [], nextCursor: next)
            }
            throw ProbeError("多页重复游标未被拒绝。")
        } catch let error as ProbeError where error.localizedDescription.contains("重复的历史分页游标") {}
        print("Codex context probe self-check passed.")
    }
}
#endif
