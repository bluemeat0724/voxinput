import Foundation

extension CorrectionClient {
    static func selfCheck() async throws {
        let testCases = CorrectionFixture.routes
        let providers = testCases.map { route in
            CorrectionProvider(kind: route.kind, name: route.name, baseURL: route.base,
                               key: route.key, models: [route.model, "other-model"])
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
        guard (try? DictionaryEntry.load(from: dictionaryFile)) == nil else {
            throw AudioInputError("A damaged dictionary must fail to load.")
        }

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
        guard (try? CorrectionMemory.load(from: memoryFile)) == nil else {
            throw AudioInputError("Damaged Memory must fail to load.")
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CorrectionFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for (route, profile) in zip(testCases, saved) {
            let selection = CorrectionSelection(providerID: profile.id, modelID: route.model)
            let matching = saved.filter { $0.contains(selection) }
            guard matching.count == 1, let provider = matching.first,
                  try await CorrectionClient(provider: provider, model: selection.modelID,
                                             session: session).correct(CorrectionFixture.transcript) == route.name else {
                throw AudioInputError("Correction did not use only the chosen provider, credential, and model.")
            }
        }

        guard let first = saved.first, let custom = saved.last, let tokenPlan = saved.first(where: { $0.kind == .tokenPlan }),
              let pay = saved.first(where: { $0.kind == .payAsYouGo }) else {
            throw AudioInputError("Missing correction test providers.")
        }
        var withDictionary = custom
        withDictionary.models.append(CorrectionFixture.dictionaryModel)
        guard try await CorrectionClient(provider: withDictionary, model: CorrectionFixture.dictionaryModel,
                                         session: session).correct(CorrectionFixture.transcript, dictionary: dictionary) == custom.name else {
            throw AudioInputError("Correction must send the full saved dictionary with the transcript.")
        }
        withDictionary.models.append(contentsOf: [CorrectionFixture.memoryModel, CorrectionFixture.combinedModel])
        guard try await CorrectionClient(provider: withDictionary, model: CorrectionFixture.memoryModel,
                                         session: session).correct(CorrectionFixture.transcript, memory: memory) == custom.name,
              try await CorrectionClient(provider: withDictionary, model: CorrectionFixture.combinedModel,
                                         session: session).correct(CorrectionFixture.transcript, dictionary: dictionary,
                                                                    memory: memory) == custom.name,
              try await CorrectionClient(provider: withDictionary, model: "vendor/model",
                                         session: session).correct(CorrectionFixture.transcript, memory: " \n") == custom.name else {
            throw AudioInputError("Correction must send only enabled Memory and dictionary material.")
        }
        let deletedModel = CorrectionSelection(providerID: first.id, modelID: first.models[0])
        var edited = first
        edited.models.removeFirst()
        guard !edited.contains(deletedModel), (try? CorrectionClient(provider: edited, model: deletedModel.modelID)) == nil else {
            throw AudioInputError("A removed model must be unavailable even when the provider has other models.")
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
        mismatched = custom
        mismatched.baseURL = "https://name:secret@example.invalid/v1?key=secret"
        guard (try? mismatched.validated()) == nil else { throw AudioInputError("A custom provider accepted credentials in its URL.") }

        for (model, reason) in [("malformed", "完整"), ("truncated", "完整"), ("quota", "额度"), ("oversized", "上限")] {
            var provider = custom
            provider.models.append(model)
            let client = try CorrectionClient(provider: provider, model: model, session: session)
            do {
                _ = try await client.correct(CorrectionFixture.transcript)
            } catch let error as AudioInputError where error.message.contains(reason) {
                continue
            }
            throw AudioInputError("Correction accepted an invalid response or returned the wrong error for \(model).")
        }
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
    static let dictionaryModel = "dictionary-fixture"
    static let memoryModel = "memory-fixture"
    static let combinedModel = "dictionary-memory-fixture"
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
              key: "sk-sp-token-fixture", model: "qwen-plan-fixture"),
        Route(kind: .payAsYouGo, name: "百炼按量", base: "https://fixture.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/",
              path: "https://fixture.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions",
              key: "sk-pay-fixture", model: "qwen-pay-fixture"),
        Route(kind: .custom, name: "自定义 A", base: "https://first.example.invalid/openai/v1",
              path: "https://first.example.invalid/openai/v1/chat/completions", key: "custom-a", model: "vendor/model"),
        Route(kind: .custom, name: "自定义 B", base: "https://second.example.invalid/v1/chat/completions",
              path: "https://second.example.invalid/v1/chat/completions", key: "custom-b", model: "vendor/model"),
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
        let fixtureModels = ["malformed", "truncated", "quota", "oversized", Self.dictionaryModel,
                             Self.memoryModel, Self.combinedModel]
        guard let route = Self.routes.first(where: { authorization == "Bearer \($0.key)" }),
              let url = request.url, url.absoluteString == route.path, request.httpMethod == "POST",
              let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              Set(payload.keys) == ["model", "messages", "stream"], payload["stream"] as? Bool == false,
              let model = payload["model"] as? String,
              model == route.model || (route.name == "自定义 B" && fixtureModels.contains(model)),
              let messages = payload["messages"] as? [[String: String]], messages.count == 2,
              messages[0]["role"] == "system", messages[1]["role"] == "user",
              let content = messages[1]["content"],
              let input = try? JSONDecoder().decode(Input.self, from: Data(content.utf8)),
              input == Input(transcript: Self.transcript,
                             dictionary: [Self.dictionaryModel, Self.combinedModel].contains(model) ? Self.dictionary : nil,
                             memory: [Self.memoryModel, Self.combinedModel].contains(model) ? Self.memory : nil),
              [Self.dictionaryModel, Self.memoryModel, Self.combinedModel].contains(model)
                || (try? JSONDecoder().decode([String: String].self, from: Data(content.utf8)))
                == ["transcript": Self.transcript] else {
            client?.urlProtocol(self, didFailWithError: AudioInputError("Wrong correction route or text payload."))
            return
        }
        let output = model == "malformed" ? "解释和回答" : "{\"text\":\"\(route.name)\"}"
        let data = model == "oversized" ? Data(repeating: 32, count: CorrectionClient.responseLimit + 1)
            : (try? JSONSerialization.data(withJSONObject: ["choices": [[
                "finish_reason": model == "truncated" ? "length" : "stop",
                "message": ["content": output],
            ]]])) ?? Data()
        guard let response = HTTPURLResponse(url: url, statusCode: model == "quota" ? 429 : 200,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
