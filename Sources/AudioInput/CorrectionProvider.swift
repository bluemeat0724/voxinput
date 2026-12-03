import Foundation

struct CorrectionSelection: Equatable {
    let providerID: UUID
    let modelID: String
}

struct CorrectionProvider: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case deepSeek, tokenPlan, payAsYouGo, custom

        var title: String {
            switch self {
            case .deepSeek: "DeepSeek"
            case .tokenPlan: "阿里 · Token Plan"
            case .payAsYouGo: "阿里 · 按量付费"
            case .custom: "自定义"
            }
        }

        var defaultBaseURL: String {
            switch self {
            case .deepSeek: "https://api.deepseek.com"
            case .tokenPlan: "https://\(Configuration.Source.planHost)/compatible-mode/v1"
            case .payAsYouGo: "https://maas.qianwenaiapi.com/compatible-mode/v1"
            case .custom: ""
            }
        }
    }

    var id = UUID()
    let kind: Kind
    var name: String
    var baseURL: String
    var key = ""
    var models: [String] = []

    private static let file = Configuration.profileDirectory.appendingPathComponent("correction-providers.json")

    func contains(_ selection: CorrectionSelection) -> Bool {
        id == selection.providerID && models.contains(selection.modelID)
    }

    func validated() throws -> Self {
        var provider = self
        provider.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.models = models.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !provider.name.isEmpty, provider.name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AudioInputError("请输入服务商名称。")
        }
        guard !provider.key.isEmpty, provider.key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AudioInputError("请输入有效的 API Key。")
        }
        guard !provider.models.isEmpty,
              provider.models.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw AudioInputError("请每行填写一个有效的模型 ID。")
        }
        guard Set(provider.models).count == provider.models.count else {
            throw AudioInputError("同一服务商下的模型 ID 不能重复。")
        }
        _ = try provider.endpoint()
        return provider
    }

    func endpoint() throws -> URL {
        guard var parts = URLComponents(string: baseURL), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw AudioInputError("请输入带主机、且不含账号、查询参数或片段的 HTTPS Base URL。")
        }
        let suffix = "/chat/completions"
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix(suffix) { path.removeLast(suffix.count) }

        if kind != .custom, let port = parts.port, port != 443 {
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
        case .custom:
            break
        }

        parts.percentEncodedPath = path + suffix
        guard let endpoint = parts.url else { throw AudioInputError("Base URL 无效。") }
        return endpoint
    }

    static func load(from file: URL = Self.file) throws -> [Self] {
        do {
            let providers = try JSONDecoder().decode([Self].self, from: Data(contentsOf: file))
            return try validated(providers)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            throw AudioInputError("无法读取纠错服务商配置。请检查文件后重新打开设置。")
        }
    }

    static func save(_ providers: [Self], to file: URL = Self.file) throws -> [Self] {
        let providers = try validated(providers)
        do { try Configuration.saveProfile(providers, at: file) }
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
