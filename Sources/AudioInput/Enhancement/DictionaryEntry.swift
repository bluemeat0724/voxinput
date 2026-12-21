import Foundation

struct DictionaryEntry: Codable, Equatable {
    var standard: String
    var misrecognitions: [String] = []

    struct ValidationError: LocalizedError {
        let row: Int
        let message: InterfaceText

        var text: InterfaceText { "第 \(row + 1) 条\(message)" }
        var errorDescription: String? { text.string }
    }

    private static let file = Configuration.profileDirectory.appendingPathComponent("correction-dictionary.json")
    private static let limit = 8 * 1024

    static func load(from file: URL = Self.file) throws -> [Self] {
        guard let data = try Configuration.readBoundedData(
            at: file,
            limit: limit,
            oversizedMessage: "词典超过 8 KiB。",
            readErrorMessage: "无法读取词典。请检查 correction-dictionary.json 后重新打开设置。"
        ) else { return [] }
        do { return try validated(JSONDecoder().decode([Self].self, from: data)) }
        catch let error as AudioInputError { throw error }
        catch { throw AudioInputError("无法读取词典。请检查 correction-dictionary.json 后重新打开设置。") }
    }

    static func save(_ entries: [Self], to file: URL = Self.file) throws -> [Self] {
        let (entries, data) = try validatedEncoded(entries)
        do { try Configuration.saveProfile(data, at: file) }
        catch { throw AudioInputError("无法保存词典。请检查配置目录权限和磁盘空间。") }
        return entries
    }

    private static func validated(_ entries: [Self]) throws -> [Self] {
        try validatedEncoded(entries).entries
    }

    private static func validatedEncoded(_ entries: [Self]) throws -> (entries: [Self], data: Data) {
        var owners: [String: Int] = [:]
        let entries = try entries.enumerated().map { row, entry in
            let standard = entry.standard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !standard.isEmpty, standard.rangeOfCharacter(from: .newlines) == nil else {
                throw ValidationError(row: row, message: "需要填写一行标准写法。")
            }
            let key = standard.lowercased()
            if let other = owners[key] {
                throw ValidationError(row: row, message: "与第 \(other + 1) 条重复。")
            }
            owners[key] = row

            var seen: Set<String> = []
            var misrecognitions: [String] = []
            for raw in entry.misrecognitions {
                let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !term.isEmpty else { continue }
                guard term.rangeOfCharacter(from: .newlines) == nil else {
                    throw ValidationError(row: row, message: "的误识词须逐行填写。")
                }
                let key = term.lowercased()
                if let other = owners[key], other != row {
                    throw ValidationError(row: row, message: "的误识词与第 \(other + 1) 条冲突。")
                }
                owners[key] = row
                if seen.insert(key).inserted { misrecognitions.append(term) }
            }
            return Self(standard: standard, misrecognitions: misrecognitions)
        }
        let data = try JSONEncoder().encode(entries)
        guard data.count <= limit else { throw AudioInputError("词典超过 8 KiB。") }
        return (entries, data)
    }
}
