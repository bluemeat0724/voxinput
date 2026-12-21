import Foundation

struct RewriteTemplate: Codable, Equatable, Identifiable {
    static let englishToChineseID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    static let chineseToEnglishID = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    static let polishEnglishID = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!

    var id = UUID()
    var name: String
    var prompt: String
    var isBuiltIn = false

    var displayName: InterfaceText {
        guard name == Self.builtIn(for: id)?.name else { return .verbatim(name) }
        return switch id {
        case Self.englishToChineseID: "英文翻译中文"
        case Self.chineseToEnglishID: "中文翻译英文"
        case Self.polishEnglishID: "润色英文"
        default: .verbatim(name)
        }
    }

    static let defaults: [Self] = [
        Self(
            id: englishToChineseID,
            name: "英文翻译中文",
            prompt: "将输入的英文内容准确、自然地翻译成简体中文。保留原有的专业术语、代码标识符、数字、格式和段落结构。不要添加解释或多余内容。",
            isBuiltIn: true
        ),
        Self(
            id: chineseToEnglishID,
            name: "中文翻译英文",
            prompt: "将输入的中文内容准确、自然、地道地翻译成英文。保留原有的专业术语、代码标识符、数字、格式和段落结构。不要添加解释或多余内容。",
            isBuiltIn: true
        ),
        Self(
            id: polishEnglishID,
            name: "Polish English",
            prompt: "Polish the input English text for clarity, grammar, natural phrasing, and conciseness while preserving the original meaning, tone, technical terms, numbers, and formatting. Do not add explanations.",
            isBuiltIn: true
        ),
    ]

    static func builtIn(for id: UUID) -> Self? {
        defaults.first { $0.id == id }
    }

    static func sampleText(for template: Self) -> String {
        switch template.id {
        case englishToChineseID:
            return "Please check the release notes before deploying the new build."
        case chineseToEnglishID:
            return "发布新版本前，请先核对更新日志并运行自检。"
        case polishEnglishID:
            return "I think maybe we should check this bug quickly because user are waiting for fix."
        default:
            return "请帮我把这段用于测试改写效果的文字处理得更清晰自然。"
        }
    }

    private static let file = Configuration.profileDirectory.appendingPathComponent("rewrite-templates.json")
    static let fileLimit = 64 * 1024

    static func load(from file: URL = Self.file) throws -> [Self] {
        guard let data = try Configuration.readBoundedData(
            at: file,
            limit: fileLimit,
            oversizedMessage: "改写模板配置超过 64 KiB。请备份或清理 \(file.lastPathComponent) 后重新打开设置。",
            readErrorMessage: "无法读取改写模板配置。请检查 \(file.lastPathComponent) 后重新打开设置。"
        ) else { return defaults }
        do { return try validated(JSONDecoder().decode([Self].self, from: data)) }
        catch let error as AudioInputError { throw error }
        catch { throw AudioInputError("无法读取改写模板配置。请检查 \(file.lastPathComponent) 后重新打开设置。") }
    }

    static func save(_ templates: [Self], to file: URL = Self.file) throws -> [Self] {
        let (normalized, data) = try validatedEncoded(templates)
        do { try Configuration.saveProfile(data, at: file) }
        catch { throw AudioInputError("无法保存改写模板配置。请检查配置目录权限和磁盘空间。") }
        return normalized
    }

    static func restoringDefaults(in templates: [Self]) -> [Self] {
        var result = templates
        let builtInIDs = Set(defaults.map(\.id))
        let builtInNames = Set(defaults.map { $0.name.lowercased() })
        var usedNames = builtInNames
        for index in result.indices where !builtInIDs.contains(result[index].id) {
            let trimmed = result[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
            if usedNames.contains(trimmed.lowercased()) {
                var suffix = 2
                var candidate = "\(trimmed) (\(suffix))"
                while usedNames.contains(candidate.lowercased()) {
                    suffix += 1
                    candidate = "\(trimmed) (\(suffix))"
                }
                result[index].name = candidate
                usedNames.insert(candidate.lowercased())
            } else {
                usedNames.insert(trimmed.lowercased())
            }
        }
        for builtIn in defaults {
            if let index = result.firstIndex(where: { $0.id == builtIn.id }) {
                result[index] = builtIn
            } else {
                result.append(builtIn)
            }
        }
        return result
    }

    private static func validated(_ templates: [Self]) throws -> [Self] {
        try validatedEncoded(templates).templates
    }

    private static func validatedEncoded(_ templates: [Self]) throws -> (templates: [Self], data: Data) {
        guard !templates.isEmpty else {
            throw AudioInputError("至少需要保留一个改写模板。")
        }
        var ids: Set<UUID> = []
        var names: Set<String> = []
        let normalized = try templates.map { template -> Self in
            let name = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = template.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw AudioInputError("请为每个改写模板填写单行名称。")
            }
            guard !prompt.isEmpty else {
                throw AudioInputError("模板「\(name)」的 Prompt 不能为空。")
            }
            guard ids.insert(template.id).inserted else {
                throw AudioInputError("改写模板配置包含重复标识。")
            }
            guard names.insert(name.lowercased()).inserted else {
                throw AudioInputError("改写模板名称「\(name)」重复，请使用不同名称。")
            }
            return Self(id: template.id, name: name, prompt: prompt, isBuiltIn: builtIn(for: template.id) != nil)
        }
        let data: Data
        do { data = try JSONEncoder().encode(normalized) }
        catch { throw AudioInputError("无法保存改写模板配置。请检查配置目录权限和磁盘空间。") }
        guard data.count <= fileLimit else {
            throw AudioInputError("改写模板配置超过 64 KiB 上限。")
        }
        return (normalized, data)
    }
}

struct RewriteSettings: Equatable {
    static let defaultHotKey = CommandGesture.Side.left.rawValue

    var enabled = true
    var shortcut = defaultHotKey
    var selectedTemplateID = RewriteTemplate.englishToChineseID
    var providerID: UUID?

    private static let key = "rewriteSettings"

    static func load(from preferences: UserDefaults) -> Self {
        guard let record = preferences.dictionary(forKey: key) else {
            return Self()
        }
        let enabled = record["enabled"] as? Bool ?? true
        let rawShortcut = (record["shortcut"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortcut = (rawShortcut?.isEmpty == false ? rawShortcut : nil) ?? defaultHotKey
        let templateID = (record["selectedTemplateID"] as? String).flatMap(UUID.init(uuidString:))
            ?? RewriteTemplate.englishToChineseID
        let providerID = (record["providerID"] as? String).flatMap(UUID.init(uuidString:))
        return Self(enabled: enabled, shortcut: shortcut, selectedTemplateID: templateID, providerID: providerID)
    }

    func save(in preferences: UserDefaults) {
        var record: [String: Any] = [
            "enabled": enabled,
            "shortcut": shortcut,
            "selectedTemplateID": selectedTemplateID.uuidString,
        ]
        if let providerID {
            record["providerID"] = providerID.uuidString
        }
        preferences.set(record, forKey: Self.key)
    }

    func resolvedTemplate(in templates: [RewriteTemplate]) -> RewriteTemplate? {
        templates.first { $0.id == selectedTemplateID } ?? templates.first
    }

    func resolvedProvider(in providers: [CorrectionProvider], fallbackID: UUID?) -> CorrectionProvider? {
        let targetID = providerID ?? fallbackID
        guard let targetID else { return nil }
        return providers.first { $0.id == targetID }
    }
}
