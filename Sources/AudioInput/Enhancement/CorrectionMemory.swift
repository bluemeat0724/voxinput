import Foundation

enum CorrectionMemory {
    static let limit = 8 * 1024

    private static let file = Configuration.profileDirectory.appendingPathComponent("correction-memory.txt")

    static func load(from file: URL = Self.file) throws -> String {
        guard let data = try Configuration.readBoundedData(
            at: file,
            limit: limit,
            oversizedMessage: "Memory 超过 8 KiB 或不是 UTF-8 文本。",
            readErrorMessage: "无法读取 Memory。请检查配置文件后重新打开设置。"
        ) else { return "" }
        guard let content = String(data: data, encoding: .utf8) else {
            throw AudioInputError("Memory 超过 8 KiB 或不是 UTF-8 文本。")
        }
        return content
    }

    static func save(_ content: String, to file: URL = Self.file) throws -> String {
        let content = hasContent(content) ? content : ""
        guard content.utf8.count <= limit else { throw AudioInputError("Memory 超过 8 KiB。") }
        do { try Configuration.saveProfile(Data(content.utf8), at: file) }
        catch { throw AudioInputError("无法保存 Memory。请检查配置目录权限和磁盘空间。") }
        return content
    }

    static func hasContent(_ content: String) -> Bool {
        content.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}
