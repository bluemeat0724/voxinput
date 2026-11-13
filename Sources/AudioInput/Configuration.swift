import Foundation
import Security

struct Configuration {
    enum Mode: String { case toggle, hold }

    enum Source: String, CaseIterable {
        case local, plan
        case payAsYouGo = "pay-as-you-go"
        case deepSeek = "deepseek"

        var title: String {
            switch self {
            case .local: "本地 · SenseVoice Small"
            case .plan: "千问 · Token Plan"
            case .payAsYouGo: "千问 · 按量付费"
            case .deepSeek: "DeepSeek ASR"
            }
        }

        static let planHost = "token-plan.maas.qianwenaiapi.com"

        var defaultBaseURL: String {
            if self == .deepSeek { return "https://api.deepseek.com" }
            let host = self == .plan ? Self.planHost : "maas.qianwenaiapi.com"
            return "https://\(host)/api/v1"
        }
    }

    static let dataDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/audio_input", isDirectory: true)
    static let modelDirectory = dataDirectory.appendingPathComponent("models/sensevoice-small", isDirectory: true)
    static let defaultHotKey = "ctrl+opt+space"
}

struct CloudProfile: Codable {
    let key: String
    let baseURL: String

    private static let directory = Configuration.dataDirectory.appendingPathComponent("profiles", isDirectory: true)

    func recognizer(for source: Configuration.Source) throws -> ([Float]) async throws -> String {
        if source == .deepSeek { return try DeepSeekRecognizer(key: key).recognize }
        return try QwenRecognizer(source: source, profile: self).recognize
    }

    static func load(_ source: Configuration.Source) throws -> Self? {
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent(source.rawValue + ".json"))
            return try JSONDecoder().decode(Self.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Existing installations can copy their previous profile on first use.
            guard let profile = legacyProfile(source) else { return nil }
            try profile.save(source)
            return profile
        } catch {
            throw AudioInputError("无法读取\(source.title)配置。请在识别设置中重新保存。")
        }
    }

    func save(_ source: Configuration.Source) throws {
        let files = FileManager.default
        let directory = Self.directory
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let staging = directory.appendingPathComponent(UUID().uuidString)
            defer { try? files.removeItem(at: staging) }
            try JSONEncoder().encode(self).write(to: staging, options: .withoutOverwriting)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
            let destination = directory.appendingPathComponent(source.rawValue + ".json")
            guard rename(staging.path, destination.path) == 0 else {
                throw POSIXError(.EIO)
            }
        } catch {
            throw AudioInputError("无法保存\(source.title)配置。请检查配置目录的写入权限和可用空间。")
        }
    }

    private static func legacyProfile(_ source: Configuration.Source) -> Self? {
        guard source == .plan || source == .payAsYouGo else { return nil }
        // These profiles used the file-based keychain. Skip items that would require a prompt.
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "local.audio-input.qwen",
            kSecAttrAccount: source.rawValue, kSecReturnData: true,
            kSecUseAuthenticationUI: kSecUseAuthenticationUISkip,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
