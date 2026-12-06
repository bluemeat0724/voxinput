import Foundation

extension CorrectionClient {
    static func selfCheck() async throws {
        let testCases = CorrectionFixture.routes
        let providers = testCases.map { route in
            CorrectionProvider(kind: route.kind, name: route.name, baseURL: route.base, key: route.key)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("correction-providers.json")
        let saved = try CorrectionProvider.save(providers, to: file)
        let files = FileManager.default
        guard try CorrectionProvider.load(from: file) == saved,
              try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700,
              try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600 else {
            throw AudioInputError("Correction profiles should preserve provider IDs and use private atomic storage.")
        }
        guard (try? CorrectionProvider.save(providers + [providers[0]], to: file)) == nil,
              try CorrectionProvider.load(from: file) == saved else {
            throw AudioInputError("An invalid catalog save must preserve the previous providers.")
        }

        let dictionaryFile = directory.appendingPathComponent("correction-dictionary.json")
        guard try DictionaryEntry.load(from: dictionaryFile).isEmpty else {
            throw AudioInputError("A missing dictionary should load as empty.")
        }
        let dictionary = try DictionaryEntry.save([
            DictionaryEntry(standard: " OpenAI ", misrecognitions: [" openai ", "OPENAI", "欧喷 AI", " "]),
            CorrectionFixture.dictionary[1],
        ], to: dictionaryFile)
        guard dictionary == CorrectionFixture.dictionary,
              try DictionaryEntry.load(from: dictionaryFile) == dictionary,
              try files.attributesOfItem(atPath: dictionaryFile.path)[.posixPermissions] as? Int == 0o600 else {
            throw AudioInputError("Dictionary saving must preserve spelling and use private storage.")
        }
        for invalid in [
            [DictionaryEntry(standard: " ")],
            dictionary + [DictionaryEntry(standard: "OPENAI")],
            dictionary + [DictionaryEntry(standard: "另一条", misrecognitions: ["欧喷 AI"])],
            dictionary + [DictionaryEntry(standard: "另一条", misrecognitions: ["OpenAI"])],
            [DictionaryEntry(standard: String(repeating: "词", count: 3_000))],
        ] {
            guard (try? DictionaryEntry.save(invalid, to: dictionaryFile)) == nil,
                  try DictionaryEntry.load(from: dictionaryFile) == dictionary else {
                throw AudioInputError("Invalid or oversized dictionaries must preserve the saved entries.")
            }
        }
        let editedDictionary = [DictionaryEntry(standard: "VoxInput")]
        _ = try DictionaryEntry.save(editedDictionary, to: dictionaryFile)
        guard try DictionaryEntry.load(from: dictionaryFile) == editedDictionary else {
            throw AudioInputError("Dictionary edits must survive reloading.")
        }
        _ = try DictionaryEntry.save([], to: dictionaryFile)
        guard try DictionaryEntry.load(from: dictionaryFile).isEmpty else {
            throw AudioInputError("Deleting the final entry must save an empty dictionary.")
        }
        try Data("corrupt".utf8).write(to: dictionaryFile)
        do {
            _ = try DictionaryEntry.load(from: dictionaryFile)
            throw AudioInputError("A damaged dictionary must fail to load.")
        } catch let error as AudioInputError where error.message.contains("无法读取词典") {}
        try Data(repeating: UInt8(ascii: " "), count: 8 * 1024 + 1).write(to: dictionaryFile)
        do {
            _ = try DictionaryEntry.load(from: dictionaryFile)
            throw AudioInputError("An oversized dictionary must fail to load.")
        } catch let error as AudioInputError where error.message.contains("超过 8 KiB") {}

        let memoryFile = directory.appendingPathComponent("correction-memory.txt")
        guard try CorrectionMemory.load(from: memoryFile).isEmpty else {
            throw AudioInputError("A missing Memory should load as empty.")
        }
        let memory = "项目：VoxInput\nSDK 统一写作 SDK。\n保留 Swift 的大小写。"
        guard try CorrectionMemory.save(memory, to: memoryFile) == memory,
              try CorrectionMemory.load(from: memoryFile) == memory,
              try files.attributesOfItem(atPath: memoryFile.path)[.posixPermissions] as? Int == 0o600 else {
            throw AudioInputError("Memory saving must preserve multiline text and use private storage.")
        }
        guard try CorrectionMemory.save(" \n\t", to: memoryFile).isEmpty,
              try CorrectionMemory.load(from: memoryFile).isEmpty else {
            throw AudioInputError("Saving empty Memory must clear it.")
        }
        _ = try CorrectionMemory.save(memory, to: memoryFile)
        guard (try? CorrectionMemory.save(String(repeating: "a", count: CorrectionMemory.limit + 1), to: memoryFile)) == nil,
              try CorrectionMemory.load(from: memoryFile) == memory else {
            throw AudioInputError("Oversized Memory must preserve the saved content.")
        }
        try Data([0xff]).write(to: memoryFile)
        do {
            _ = try CorrectionMemory.load(from: memoryFile)
            throw AudioInputError("Damaged Memory must fail to load.")
        } catch let error as AudioInputError where error.message.contains("超过 8 KiB 或不是 UTF-8") {}
        try Data(repeating: UInt8(ascii: "a"), count: CorrectionMemory.limit + 1).write(to: memoryFile)
        do {
            _ = try CorrectionMemory.load(from: memoryFile)
            throw AudioInputError("Oversized Memory must fail to load.")
        } catch let error as AudioInputError where error.message.contains("超过 8 KiB 或不是 UTF-8") {}

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CorrectionFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for (route, provider) in zip(testCases, saved) {
            guard try await CorrectionClient(provider: provider, session: session)
                .correct(CorrectionFixture.transcript) == route.name else {
                throw AudioInputError("Correction did not use the chosen provider and its preset.")
            }
        }

        let deepSeek = saved[0], tokenPlan = saved[1], pay = saved[2], gemini = saved[3]
        let legacyFile = directory.appendingPathComponent("legacy-providers.json")
        var legacy = deepSeek
        legacy.models = ["deepseek-v4-pro"]
        legacy.thinkingByModel = ["deepseek-v4-pro": .reasoningEffortLow]
        let archived = CorrectionProvider(kind: .custom, name: "Legacy gateway",
                                          baseURL: "https://example.invalid/v1", key: "legacy-key",
                                          models: ["vendor/model"], thinkingByModel: ["vendor/model": .nonThinking])
        try Configuration.saveProfile([legacy, archived], at: legacyFile)
        let upgraded = try CorrectionProvider.load(from: legacyFile)
        guard upgraded == [deepSeek], try upgraded[0].preset.id == "deepseek-flash",
              (try? CorrectionClient(provider: archived, session: session)) == nil else {
            throw AudioInputError("Legacy settings must resolve to the shipped preset without routing to archived gateways.")
        }
        _ = try CorrectionProvider.save(upgraded, to: legacyFile)
        guard try JSONDecoder().decode([CorrectionProvider].self, from: Data(contentsOf: legacyFile)) == [deepSeek, archived],
              (try? CorrectionProvider.Preset.decode(Data(#"{"deepSeek":{"id":"missing"}}"#.utf8))) == nil else {
            throw AudioInputError("Saving must preserve archived gateways and reject invalid JSON presets.")
        }
        do {
            _ = try CorrectionProvider.Preset.load(from: nil)
            throw AudioInputError("A missing preset bundle must fail to load.")
        } catch let error as AudioInputError where error.message.contains("缺少纠错模型预设") {}
        let invalidPresetFile = directory.appendingPathComponent("invalid-presets.json")
        try Data(#"{"deepSeek":{"id":"deepseek-flash","name":"DeepSeek","thinking":"thinkingDisabled"}}"#.utf8)
            .write(to: invalidPresetFile)
        do {
            _ = try CorrectionProvider.Preset.load(from: invalidPresetFile)
            throw AudioInputError("An incomplete preset file must fail to load.")
        } catch let error as AudioInputError where error.message.contains("纠错模型预设无效") {}
        try Data("{not-json".utf8).write(to: invalidPresetFile)
        do {
            _ = try CorrectionProvider.Preset.load(from: invalidPresetFile)
            throw AudioInputError("A malformed preset file must fail to load.")
        } catch let error as AudioInputError where error.message.contains("无法加载纠错模型预设") {}

        for (scenario, entries, note) in [("dictionary", dictionary, nil), ("memory", [], memory),
                                          ("combined", dictionary, memory), ("empty-memory", [], " \n")] {
            var provider = deepSeek
            provider.key += "-" + scenario
            guard try await CorrectionClient(provider: provider, session: session)
                .correct(CorrectionFixture.transcript, dictionary: entries, memory: note) == deepSeek.name else {
                throw AudioInputError("Correction must send only enabled Memory and dictionary material.")
            }
        }
        var mismatched = tokenPlan
        mismatched.baseURL = pay.baseURL
        guard (try? mismatched.validated()) == nil else { throw AudioInputError("Token Plan accepted a pay-as-you-go endpoint.") }
        mismatched = pay
        mismatched.key = tokenPlan.key
        guard (try? mismatched.validated()) == nil else { throw AudioInputError("Pay-as-you-go accepted a Token Plan key.") }
        mismatched = tokenPlan
        mismatched.baseURL = "https://token-plan.maas.qianwenaiapi.com.example.invalid/compatible-mode/v1"
        guard (try? mismatched.validated()) == nil else { throw AudioInputError("Token Plan accepted an unofficial host.") }
        mismatched = deepSeek
        mismatched.baseURL = "https://name:secret@api.deepseek.com/v1?key=secret"
        guard (try? mismatched.validated()) == nil else { throw AudioInputError("A provider accepted credentials in its URL.") }
        mismatched = gemini
        mismatched.baseURL = "https://generativelanguage.googleapis.com.example.invalid/v1beta"
        guard (try? mismatched.validated()) == nil else { throw AudioInputError("Gemini accepted an unofficial host.") }
        for badHost in [
            "https://.cn-beijing.maas.aliyuncs.com/compatible-mode/v1",
            "https://ws..maas.aliyuncs.com/compatible-mode/v1",
            "https://-bad.cn-beijing.maas.aliyuncs.com/compatible-mode/v1",
            "https://maas.qianwenaiapi.com:8443/compatible-mode/v1",
        ] {
            mismatched = pay
            mismatched.baseURL = badHost
            guard (try? mismatched.validated()) == nil else {
                throw AudioInputError("Pay-as-you-go correction accepted an invalid workspace host or port: \(badHost)")
            }
        }
        let boundaryFile = directory.appendingPathComponent("boundary-providers.json")
        var exactProvider = deepSeek
        exactProvider.key = "k"
        let basePayloadSize = try JSONEncoder().encode([exactProvider]).count
        exactProvider.key = String(repeating: "k", count: CorrectionProvider.fileLimit - basePayloadSize + 1)
        guard try JSONEncoder().encode([exactProvider]).count == CorrectionProvider.fileLimit else {
            throw AudioInputError("Correction provider boundary fixture did not match the exact byte limit.")
        }
        let savedExact = try CorrectionProvider.save([exactProvider], to: boundaryFile)
        guard try CorrectionProvider.load(from: boundaryFile) == savedExact else {
            throw AudioInputError("A correction provider catalog at the exact size limit should save and reload.")
        }
        var tooLargeProvider = exactProvider
        tooLargeProvider.key += "x"
        do {
            _ = try CorrectionProvider.save([tooLargeProvider], to: boundaryFile)
            throw AudioInputError("An oversized correction provider catalog must be rejected before writing.")
        } catch let error as AudioInputError where error.message.contains("超过大小上限") {}
        guard try CorrectionProvider.load(from: boundaryFile) == savedExact else {
            throw AudioInputError("Rejecting an oversized provider save must preserve the previous file.")
        }

        let archivedOverflowFile = directory.appendingPathComponent("archived-overflow-providers.json")
        var largeArchived = archived
        largeArchived.key = String(repeating: "a", count: CorrectionProvider.fileLimit - 1024)
        try Configuration.saveProfile([deepSeek, largeArchived], at: archivedOverflowFile)
        var pushingProvider = deepSeek
        pushingProvider.key = String(repeating: "k", count: 2048)
        do {
            _ = try CorrectionProvider.save([pushingProvider], to: archivedOverflowFile)
            throw AudioInputError("Oversized provider save including archived entries must be rejected.")
        } catch let error as AudioInputError where error.message.contains("超过大小上限") {}
        guard try CorrectionProvider.load(from: archivedOverflowFile) == [deepSeek],
              try JSONDecoder().decode([CorrectionProvider].self, from: Data(contentsOf: archivedOverflowFile))
                == [deepSeek, largeArchived] else {
            throw AudioInputError("Rejecting an archived-overflow save must preserve both active and archived entries.")
        }

        let oversizedProviders = directory.appendingPathComponent("oversized-providers.json")
        let oversizedBytes = Data(repeating: UInt8(ascii: " "), count: CorrectionProvider.fileLimit + 1)
        try oversizedBytes.write(to: oversizedProviders)
        do {
            _ = try CorrectionProvider.load(from: oversizedProviders)
            throw AudioInputError("An oversized provider config must fail to load.")
        } catch let error as AudioInputError where error.message.contains("超过大小上限")
            && error.message.contains(oversizedProviders.lastPathComponent) {}
        do {
            _ = try CorrectionProvider.save([deepSeek], to: oversizedProviders)
            throw AudioInputError("Saving over an unreadably oversized provider file must fail without discarding it.")
        } catch let error as AudioInputError where error.message.contains("超过大小上限") {}
        guard try Data(contentsOf: oversizedProviders) == oversizedBytes else {
            throw AudioInputError("Failed save over an oversized provider file must leave it untouched.")
        }
        try files.removeItem(at: oversizedProviders)
        _ = try CorrectionProvider.save([deepSeek], to: oversizedProviders)
        guard try CorrectionProvider.load(from: oversizedProviders) == [deepSeek] else {
            throw AudioInputError("Removing an oversized provider file should allow saving and reloading again.")
        }

        for (model, reason) in [("malformed", "完整"), ("truncated", "完整"), ("quota", "额度"),
                                ("oversized", "上限"), ("reasoning-content", "启用了思考"), ("reasoning-tokens", "启用了思考")] {
            var provider = deepSeek
            provider.key += "-" + model
            let client = try CorrectionClient(provider: provider, session: session)
            do {
                _ = try await client.correct(CorrectionFixture.transcript)
            } catch let error as AudioInputError where error.message.contains(reason) {
                continue
            }
            throw AudioInputError("Correction accepted an invalid response or returned the wrong error for \(model).")
        }

        var truncatedGemini = gemini
        truncatedGemini.key = "gemini-truncated"
        do {
            _ = try await CorrectionClient(provider: truncatedGemini, session: session).correct(CorrectionFixture.transcript)
            throw AudioInputError("Gemini accepted a truncated correction.")
        } catch let error as AudioInputError where error.message.contains("完整") {}
    }
}

private final class CorrectionFixture: URLProtocol, @unchecked Sendable {
    struct Route: Sendable {
        let kind: CorrectionProvider.Kind
        let name: String
        let base: String
        let path: String
        let key: String
        let model: String

    }

    private struct Input: Decodable, Equatable {
        let transcript: String
        let dictionary: [DictionaryEntry]?
        let memory: String?
    }

    static let transcript = "检查 Swift PR #42，版本 1.2.3。\n保留引号 \"main\"。"
    static let dictionary = [
        DictionaryEntry(standard: "OpenAI", misrecognitions: ["openai", "欧喷 AI"]),
        DictionaryEntry(standard: "C++ \"SDK\""),
    ]
    static let memory = "项目：VoxInput\nSDK 统一写作 SDK。\n保留 Swift 的大小写。"
    static let routes = [
        Route(kind: .deepSeek, name: "DeepSeek", base: CorrectionProvider.Kind.deepSeek.defaultBaseURL,
              path: "https://api.deepseek.com/chat/completions", key: "deepseek-fixture", model: "deepseek-flash"),
        Route(kind: .tokenPlan, name: "Token Plan", base: CorrectionProvider.Kind.tokenPlan.defaultBaseURL,
              path: "https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1/chat/completions",
              key: "sk-sp-token-fixture", model: "qwen3.8-flash"),
        Route(kind: .payAsYouGo, name: "百炼按量", base: "https://fixture.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/",
              path: "https://fixture.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions",
              key: "sk-pay-fixture", model: "qwen3.8-flash"),
        Route(kind: .gemini, name: "Gemini", base: "https://generativelanguage.googleapis.com/v1beta",
              path: "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent",
              key: "gemini-fixture", model: "gemini-3.8-flash"),
    ]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let googleKey = request.value(forHTTPHeaderField: "x-goog-api-key")
        guard let route = Self.routes.first(where: {
            if $0.kind == .gemini {
                return authorization == nil && (googleKey == $0.key || googleKey == "gemini-truncated")
            }
            return googleKey == nil && (authorization == "Bearer \($0.key)"
                || ($0.kind == .deepSeek && authorization?.hasPrefix("Bearer \($0.key)-") == true))
        }), request.url?.absoluteString == route.path, request.httpMethod == "POST",
              let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            failFixture()
            return
        }
        let scenario = authorization.flatMap {
            $0.hasPrefix("Bearer \(route.key)-") ? String($0.dropFirst("Bearer \(route.key)-".count)) : nil
        }
        let content: String
        if route.kind == .gemini {
            let system = payload["systemInstruction"] as? [String: [[String: String]]]
            let contents = payload["contents"] as? [[String: Any]]
            let config = payload["generationConfig"] as? [String: [String: String]]
            guard Set(payload.keys) == ["systemInstruction", "contents", "generationConfig"],
                  config == ["thinkingConfig": ["thinkingLevel": "LOW"]],
                  system?["parts"]?.first?["text"]?.contains("纠正语音转写") == true,
                  contents?.count == 1, contents?.first?["role"] as? String == "user",
                  let parts = contents?.first?["parts"] as? [[String: String]], let text = parts.first?["text"] else {
                failFixture()
                return
            }
            content = text
        } else {
            let thinkingKeys = Set(payload.keys).subtracting(["model", "messages", "stream"])
            let validThinking = route.kind == .deepSeek
                ? thinkingKeys == ["thinking"] && payload["thinking"] as? [String: String] == ["type": "disabled"]
                : thinkingKeys == ["enable_thinking"] && payload["enable_thinking"] as? Bool == false
            guard payload["stream"] as? Bool == false, payload["model"] as? String == route.model,
                  let messages = payload["messages"] as? [[String: String]], messages.count == 2,
                  messages[0]["role"] == "system", messages[1]["role"] == "user",
                  let text = messages[1]["content"], validThinking else {
                failFixture()
                return
            }
            content = text
        }
        guard let input = try? JSONDecoder().decode(Input.self, from: Data(content.utf8)),
              input == Input(transcript: Self.transcript,
                             dictionary: scenario == "dictionary" || scenario == "combined" ? Self.dictionary : nil,
                             memory: scenario == "memory" || scenario == "combined" ? Self.memory : nil),
              ["dictionary", "memory", "combined"].contains(scenario ?? "")
                || (try? JSONDecoder().decode([String: String].self, from: Data(content.utf8)))
                == ["transcript": Self.transcript] else {
            failFixture()
            return
        }
        let output = scenario == "malformed" ? "解释和回答" : "{\"text\":\"\(route.name)\"}"
        var responseBody: [String: Any]
        if route.kind == .gemini {
            responseBody = ["candidates": [[
                "finishReason": googleKey == "gemini-truncated" ? "MAX_TOKENS" : "STOP",
                "content": ["parts": [["thought": true, "text": "private reasoning"], ["text": output]]],
            ]]]
        } else {
            var message = ["content": output]
            if scenario == "reasoning-content" { message["reasoning_content"] = "private reasoning" }
            responseBody = ["choices": [["finish_reason": scenario == "truncated" ? "length" : "stop", "message": message]]]
            if scenario == "reasoning-tokens" { responseBody["usage"] = ["completion_tokens_details": ["reasoning_tokens": 12]] }
        }
        let data = scenario == "oversized" ? Data(repeating: 32, count: CorrectionClient.responseLimit + 1)
            : (try? JSONSerialization.data(withJSONObject: responseBody)) ?? Data()
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: scenario == "quota" ? 429 : 200,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else {
            failFixture()
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func failFixture() {
        client?.urlProtocol(self, didFailWithError: AudioInputError("Wrong correction route or text payload."))
    }

    override func stopLoading() {}
}
