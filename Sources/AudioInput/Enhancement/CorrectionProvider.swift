import Foundation
import Yams

struct CorrectionProvider: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case deepSeek, tokenPlan, payAsYouGo, gemini, custom

        static let supported = allCases.filter { $0 != .custom }

        var title: String {
            switch self {
            case .deepSeek: "DeepSeek"
            case .tokenPlan: "阿里 · Token Plan"
            case .payAsYouGo: "阿里 · 按量付费"
            case .gemini: "Gemini"
            case .custom: "自定义"
            }
        }

        var defaultBaseURL: String {
            switch self {
            case .deepSeek: "https://api.deepseek.com"
            case .tokenPlan: "https://\(Configuration.Source.planHost)/compatible-mode/v1"
            case .payAsYouGo: "https://maas.qianwenaiapi.com/compatible-mode/v1"
            case .gemini: Configuration.geminiBaseURL
            case .custom: ""
            }
        }
    }

    enum Thinking: String, Codable {
        case nonThinking, enableThinkingOff, thinkingDisabled
        case reasoningEffortNone, reasoningEffortMinimal, reasoningEffortLow
        case geminiLow, geminiMinimal

        var geminiLevel: String? {
            switch self {
            case .geminiLow: "LOW"
            case .geminiMinimal: "MINIMAL"
            default: nil
            }
        }

        var isMinimum: Bool {
            geminiLevel != nil || self == .reasoningEffortMinimal || self == .reasoningEffortLow
        }

        var title: String {
            if let geminiLevel { return "最低（\(geminiLevel)）" }
            if self == .reasoningEffortMinimal { return "最低（minimal）" }
            if self == .reasoningEffortLow { return "最低（low）" }
            return "关闭"
        }
    }

    struct Preset: Decodable {
        let id: String
        let name: String
        let thinking: Thinking

        static let bundled: Result<[String: Self], Error> = Result {
            do {
                let resources = Bundle.main.executableURL?.deletingLastPathComponent()
                    .appendingPathComponent("VoxInput_VoxInput.bundle")
                let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : resources.flatMap(Bundle.init(url:))
                guard let url = bundle?.url(forResource: "correction-models", withExtension: "yaml") else {
                    throw AudioInputError("缺少纠错模型预设。")
                }
                return try decode(Data(contentsOf: url))
            } catch {
                throw AudioInputError("无法加载纠错模型预设。请重新安装 VoxInput。")
            }
        }

        static func decode(_ yaml: Data) throws -> [String: Self] {
            let presets = try YAMLDecoder().decode([String: Self].self, from: yaml)
            guard Set(presets.keys) == Set(Kind.supported.map(\.rawValue)),
                  Kind.supported.allSatisfy({ kind in
                      guard let preset = presets[kind.rawValue] else { return false }
                      return !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          && preset.id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil
                          && (preset.thinking.geminiLevel != nil) == (kind == .gemini)
                  }) else {
                throw AudioInputError("纠错模型预设无效。")
            }
            return presets
        }
    }

    var id = UUID()
    let kind: Kind
    var name: String
    var baseURL: String
    var key = ""
    // Preserve these fields when saving alongside archived custom providers.
    var models: [String]?
    var thinkingByModel: [String: Thinking]?

    private static let file = Configuration.profileDirectory.appendingPathComponent("correction-providers.json")

    var preset: Preset {
        get throws {
            guard let preset = try Preset.bundled.get()[kind.rawValue] else {
                throw AudioInputError("请选择内置纠错服务商。")
            }
            return preset
        }
    }

    func validated() throws -> Self {
        var provider = self
        provider.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.models = nil
        provider.thinkingByModel = nil
        guard !provider.name.isEmpty, provider.name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AudioInputError("请输入服务商名称。")
        }
        guard !provider.key.isEmpty, provider.key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AudioInputError("请输入有效的 API Key。")
        }
        _ = try provider.endpoint()
        return provider
    }

    func endpoint() throws -> URL {
        let preset = try self.preset
        guard var parts = URLComponents(string: baseURL), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw AudioInputError("请输入带主机、且不含账号、查询参数或片段的 HTTPS Base URL。")
        }
        let suffix = "/chat/completions"
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix(suffix) { path.removeLast(suffix.count) }

        if let port = parts.port, port != 443 {
            throw AudioInputError("请使用服务商控制台提供的 HTTPS 地址。")
        }
        switch kind {
        case .deepSeek:
            guard host == "api.deepseek.com", path.isEmpty || path == "/v1" else {
                throw AudioInputError("DeepSeek 预设使用官方文本接口地址。")
            }
        case .tokenPlan, .payAsYouGo:
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            let workspace = labels.count == 5 && labels.suffix(3).elementsEqual(["maas", "aliyuncs", "com"])
            let tokenHost = host == Configuration.Source.planHost || (workspace && labels.first == "token-plan")
            let payHost = ["maas.qianwenaiapi.com", "dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com"].contains(host)
                || (workspace && !["token-plan", "coding", "coding-intl"].contains(labels[0]))
            let isTokenPlan = kind == .tokenPlan
            guard path == "/compatible-mode/v1", isTokenPlan ? tokenHost : payHost,
                  key.hasPrefix("sk-"), key.hasPrefix("sk-sp-") == isTokenPlan else {
                throw AudioInputError("请使用与\(kind.title)匹配的 API Key 和文本接口 Base URL。")
            }
        case .gemini:
            guard host == "generativelanguage.googleapis.com", ["/v1beta", "/v1beta/"].contains(parts.percentEncodedPath) else {
                throw AudioInputError("Gemini 预设使用 Google 官方文本接口地址。")
            }
            parts.percentEncodedPath = "/v1beta/models/\(preset.id):generateContent"
            guard let endpoint = parts.url else { throw AudioInputError("Base URL 无效。") }
            return endpoint
        case .custom:
            throw AudioInputError("请选择内置纠错服务商。")
        }

        parts.percentEncodedPath = path + suffix
        guard let endpoint = parts.url else { throw AudioInputError("Base URL 无效。") }
        return endpoint
    }

    static func load(from file: URL = Self.file) throws -> [Self] {
        _ = try Preset.bundled.get()
        return try validated(read(from: file).filter { $0.kind != .custom })
    }

    private static func read(from file: URL) throws -> [Self] {
        do {
            return try JSONDecoder().decode([Self].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw AudioInputError("无法读取纠错服务商配置。请检查文件后重新打开设置。")
        }
    }

    static func save(_ providers: [Self], to file: URL = Self.file) throws -> [Self] {
        let providers = try validated(providers)
        let archived = try read(from: file).filter { $0.kind == .custom }
        do { try Configuration.saveProfile(providers + archived, at: file) }
        catch { throw AudioInputError("无法保存纠错服务商配置。请检查配置目录的权限和可用空间。") }
        return providers
    }

    private static func validated(_ providers: [Self]) throws -> [Self] {
        let providers = try providers.map { try $0.validated() }
        guard Set(providers.map(\.id)).count == providers.count,
              Set(providers.map { $0.name.lowercased() }).count == providers.count else {
            throw AudioInputError("请为每个服务商使用不同的显示名称。")
        }
        return providers
    }
}
