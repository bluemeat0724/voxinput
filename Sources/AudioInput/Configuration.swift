import CryptoKit
import Darwin
import Foundation
import Security

struct Configuration {
    enum Mode: String { case toggle, hold }

    enum Source: String, CaseIterable {
        case local, plan
        case payAsYouGo = "pay-as-you-go"
        case deepSeek = "deepseek"
        case gemini

        var title: String { titleText.string }

        var titleText: InterfaceText {
            switch self {
            case .local: "本地模型"
            case .plan: "千问 · Token Plan"
            case .payAsYouGo: "千问 · 按量付费"
            case .deepSeek: "DeepSeek ASR"
            case .gemini: "Gemini ASR"
            }
        }

        static let planHost = "token-plan.maas.qianwenaiapi.com"

        static func isOfficialQwenHost(_ host: String, isPlan: Bool) -> Bool {
            let host = host.lowercased()
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            let workspace = labels.count == 5
                && labels.suffix(3).elementsEqual(["maas", "aliyuncs", "com"])
                && Configuration.isValidDNSLabel(labels[0]) && Configuration.isValidDNSLabel(labels[1])
            if isPlan {
                return host == Self.planHost || (workspace && labels[0] == "token-plan")
            }
            return ["maas.qianwenaiapi.com", "dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com"].contains(host)
                || (workspace && !["token-plan", "coding", "coding-intl"].contains(labels[0]))
        }

        var defaultBaseURL: String {
            if self == .deepSeek { return "https://api.deepseek.com" }
            if self == .gemini { return Configuration.geminiBaseURL }
            let host = self == .plan ? Self.planHost : "maas.qianwenaiapi.com"
            return "https://\(host)/api/v1"
        }
    }

    static let dataDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/audio_input", isDirectory: true)
    static let profileDirectory = dataDirectory.appendingPathComponent("profiles", isDirectory: true)
    static let defaultHotKey = "ctrl+opt+space"
    static let geminiBaseURL = "https://generativelanguage.googleapis.com/v1beta"

    static func isValidAPIKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func isValidDNSLabel(_ label: Substring) -> Bool {
        !label.isEmpty && label.first != "-" && label.last != "-"
            && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    static func readBoundedData(
        at file: URL, limit: Int, oversizedMessage: InterfaceText, readErrorMessage: InterfaceText
    ) throws -> Data? {
        do {
            let reader = try FileHandle(forReadingFrom: file)
            defer { try? reader.close() }
            let data = try reader.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw AudioInputError(oversizedMessage) }
            return data
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch let error as AudioInputError {
            throw error
        } catch {
            throw AudioInputError(readErrorMessage)
        }
    }

    static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var sha = SHA256()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty else { return false }
            sha.update(data: bytes)
            return true
        }) {}
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func saveProfile(_ data: Data, at destination: URL) throws {
        let files = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let staging = directory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: staging) }
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func saveProfile<T: Encodable>(_ profile: T, at destination: URL) throws {
        try saveProfile(JSONEncoder().encode(profile), at: destination)
    }
}

struct EnhancementSettings: Equatable {
    var cloudASREnabled = false
    var cloudASRSource: Configuration.Source?
    var correctionEnabled = false
    var correctionProviderID: UUID?
    var dictionaryEnabled = false
    var memoryEnabled = false

    var usesDictionary: Bool { correctionEnabled && dictionaryEnabled }
    var usesMemory: Bool { correctionEnabled && memoryEnabled }

    private static let key = "enhancementSettings"
    private static let legacyKey = "supplementSource"

    static func load(from preferences: UserDefaults) -> Self {
        if preferences.object(forKey: key) != nil {
            let record = preferences.dictionary(forKey: key)
            let source = (record?["cloudASRSource"] as? String).flatMap(Configuration.Source.init(rawValue:))
            let providerID = (record?["correctionProviderID"] as? String).flatMap(UUID.init(uuidString:))
            return Self(cloudASREnabled: record?["cloudASREnabled"] as? Bool == true,
                        cloudASRSource: source == .local ? nil : source,
                        correctionEnabled: record?["correctionEnabled"] as? Bool == true,
                        correctionProviderID: providerID,
                        dictionaryEnabled: record?["dictionaryEnabled"] as? Bool == true,
                        memoryEnabled: record?["memoryEnabled"] as? Bool == true)
        }

        let legacy = preferences.string(forKey: legacyKey).flatMap(Configuration.Source.init(rawValue:))
        let source = legacy == .local ? nil : legacy
        let migrated = Self(cloudASREnabled: source != nil, cloudASRSource: source)
        migrated.save(in: preferences)
        return migrated
    }

    func save(in preferences: UserDefaults) {
        var record: [String: Any] = [
            "cloudASREnabled": cloudASREnabled, "correctionEnabled": correctionEnabled,
            "dictionaryEnabled": dictionaryEnabled, "memoryEnabled": memoryEnabled,
        ]
        if let cloudASRSource { record["cloudASRSource"] = cloudASRSource.rawValue }
        if let correctionProviderID {
            record["correctionProviderID"] = correctionProviderID.uuidString
        }
        preferences.set(record, forKey: Self.key)
    }

    static func selfCheck() throws {
        let suite = "local.audio-input.self-check.\(UUID())"
        guard let preferences = UserDefaults(suiteName: suite) else {
            throw AudioInputError("Could not open isolated enhancement preferences.")
        }
        defer { preferences.removePersistentDomain(forName: suite) }
        for raw in [nil, "local", "invalid", "deepseek", "plan", "pay-as-you-go"] as [String?] {
            preferences.removeObject(forKey: key)
            preferences.set(raw, forKey: legacyKey)
            let source = raw.flatMap(Configuration.Source.init(rawValue:))
            let expected = source == .local ? nil : source
            var migrated = load(from: preferences)
            guard migrated == Self(cloudASREnabled: expected != nil, cloudASRSource: expected) else {
                throw AudioInputError("Legacy ASR selection was migrated incorrectly.")
            }
            migrated.cloudASREnabled = false
            migrated.save(in: preferences)
            guard let reopened = UserDefaults(suiteName: suite), load(from: reopened) == migrated else {
                throw AudioInputError("Disabling migrated ASR must survive reopening preferences.")
            }
        }
        preferences.set(["correctionEnabled": true], forKey: key)
        let upgraded = load(from: preferences)
        guard upgraded.correctionEnabled, !upgraded.usesDictionary, !upgraded.usesMemory else {
            throw AudioInputError("Existing correction settings must leave dictionary and Memory off by default.")
        }
        var selected = Self(cloudASREnabled: true, cloudASRSource: .plan, correctionEnabled: true,
                            correctionProviderID: UUID(),
                            dictionaryEnabled: true, memoryEnabled: true)
        preferences.set(["correctionEnabled": true, "correctionProviderID": selected.correctionProviderID?.uuidString ?? "",
                         "correctionModelID": "retired-model"], forKey: key)
        guard load(from: preferences).correctionProviderID == selected.correctionProviderID else {
            throw AudioInputError("A retired model must not clear the selected service provider.")
        }
        selected.save(in: preferences)
        guard load(from: preferences) == selected, load(from: preferences).usesDictionary,
              load(from: preferences).usesMemory else {
            throw AudioInputError("The correction model, dictionary, and Memory options must survive reopening settings.")
        }
        selected.correctionEnabled = false
        selected.save(in: preferences)
        let paused = load(from: preferences)
        guard paused.dictionaryEnabled, paused.memoryEnabled, !paused.usesDictionary, !paused.usesMemory else {
            throw AudioInputError("Disabling correction must pause dictionary and Memory while retaining their options.")
        }
    }
}

struct CloudProfile: Codable {
    let key: String
    let baseURL: String

    private static let directory = Configuration.profileDirectory

    func recognizer(for source: Configuration.Source, session: URLSession? = nil) throws -> ([Float]) async throws -> String {
        switch source {
        case .deepSeek: try DeepSeekRecognizer(key: key, session: session).recognize
        case .gemini: try GeminiRecognizer(key: key, session: session).recognize
        case .plan, .payAsYouGo: try QwenRecognizer(source: source, profile: self, session: session).recognize
        case .local: throw AudioInputError("请选择云端语音识别服务。")
        }
    }

    static let fileLimit = 16 * 1024

    static func load(_ source: Configuration.Source, in directory: URL = Self.directory) throws -> Self? {
        guard let data = try Configuration.readBoundedData(
            at: directory.appendingPathComponent(source.rawValue + ".json"),
            limit: fileLimit,
            oversizedMessage: "\(source.title)配置文件超过大小上限。请在设置的「模型服务」中重新保存。",
            readErrorMessage: "无法读取\(source.title)配置。请在设置的「模型服务」中重新保存。"
        ) else {
            guard directory == Self.directory else { return nil }
            // Existing installations can copy their previous profile on first use.
            guard let profile = legacyProfile(source) else { return nil }
            try profile.save(source, in: directory)
            return profile
        }
        do {
            return try JSONDecoder().decode(Self.self, from: data)
        } catch {
            throw AudioInputError("无法读取\(source.title)配置。请在设置的「模型服务」中重新保存。")
        }
    }

    func save(_ source: Configuration.Source, in directory: URL = Self.directory) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(self)
        } catch {
            throw AudioInputError("无法保存\(source.title)配置。请检查配置目录的写入权限和可用空间。")
        }
        guard data.count <= Self.fileLimit else {
            throw AudioInputError("\(source.title)配置超过大小上限。")
        }
        do {
            try Configuration.saveProfile(data, at: directory.appendingPathComponent(source.rawValue + ".json"))
        } catch {
            throw AudioInputError("无法保存\(source.title)配置。请检查配置目录的写入权限和可用空间。")
        }
    }

    static func selfCheck() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let baseURL = Configuration.Source.deepSeek.defaultBaseURL
        let emptySize = try JSONEncoder().encode(CloudProfile(key: "", baseURL: baseURL)).count
        let exact = CloudProfile(key: String(repeating: "k", count: fileLimit - emptySize), baseURL: baseURL)
        guard try JSONEncoder().encode(exact).count == fileLimit else {
            throw AudioInputError("Cloud profile boundary fixture did not match the exact byte limit.")
        }
        try exact.save(.deepSeek, in: directory)
        guard let loaded = try load(.deepSeek, in: directory), loaded.key == exact.key, loaded.baseURL == exact.baseURL else {
            throw AudioInputError("A cloud profile at the exact size limit should save and reload.")
        }
        let oversized = CloudProfile(key: exact.key + "x", baseURL: baseURL)
        do {
            try oversized.save(.deepSeek, in: directory)
            throw AudioInputError("An oversized cloud profile must be rejected before writing.")
        } catch let error as AudioInputError where error.message.contains("超过大小上限") {}
        guard let preserved = try load(.deepSeek, in: directory), preserved.key == exact.key else {
            throw AudioInputError("Rejecting an oversized cloud profile must preserve the existing file.")
        }
        let file = directory.appendingPathComponent(Configuration.Source.deepSeek.rawValue + ".json")
        try Data(repeating: UInt8(ascii: " "), count: fileLimit + 1).write(to: file)
        do {
            _ = try load(.deepSeek, in: directory)
            throw AudioInputError("An existing oversized cloud profile must fail to load.")
        } catch let error as AudioInputError where error.message.contains("超过大小上限") {}
        let recovered = CloudProfile(key: "sk-recovered", baseURL: baseURL)
        try recovered.save(.deepSeek, in: directory)
        guard let afterRecovery = try load(.deepSeek, in: directory), afterRecovery.key == recovered.key else {
            throw AudioInputError("Saving a valid cloud profile should overwrite and recover an oversized file.")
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
