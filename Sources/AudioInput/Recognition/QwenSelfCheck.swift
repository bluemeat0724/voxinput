import Foundation

extension QwenRecognizer {
    static func selfCheck() async throws {
        for shared in [URLSession.cloud15s, URLSession.cloud30s, URLSession.cloud60s120s] {
            let config = shared.configuration
            guard config.httpCookieStorage == nil, !config.httpShouldSetCookies,
                  config.urlCredentialStorage == nil, config.urlCache == nil else {
                throw AudioInputError("Shared cloud URLSession must disable cookies, credentials, and cache.")
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QwenFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let plan = CloudProfile(key: "sk-sp-test-key",
                               baseURL: "https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1")
        let pay = CloudProfile(key: "test-key",
                              baseURL: "https://example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/")
        for (source, profile) in [(Configuration.Source.plan, plan), (.payAsYouGo, pay)] {
            let recognizer = try QwenRecognizer(source: source, profile: profile, session: session)
            let text = try await recognizer.recognize([-1, 0, 1])
            guard text == "测试成功。" else { throw AudioInputError("Qwen fixture returned the wrong text.") }
        }
        for (source, profile) in [
            (Configuration.Source.payAsYouGo, plan), (.plan, pay),
            (.plan, CloudProfile(key: plan.key, baseURL: pay.baseURL)),
            (.payAsYouGo, CloudProfile(key: pay.key, baseURL: plan.baseURL)),
            (.payAsYouGo, CloudProfile(key: pay.key, baseURL: pay.baseURL + "?key=not-allowed")),
            (.payAsYouGo, CloudProfile(key: pay.key, baseURL: "https://proxy.example.invalid/compatible-mode/v1")),
            (.payAsYouGo, CloudProfile(key: pay.key, baseURL: "https://maas.qianwenaiapi.com:8443/compatible-mode/v1")),
            (.payAsYouGo, CloudProfile(key: pay.key, baseURL: "https://.cn-beijing.maas.aliyuncs.com/compatible-mode/v1")),
            (.payAsYouGo, CloudProfile(key: pay.key, baseURL: "https://ws..maas.aliyuncs.com/compatible-mode/v1")),
            (.plan, CloudProfile(key: plan.key, baseURL: "https://token-plan.maas.qianwenaiapi.com:8443/compatible-mode/v1")),
        ] {
            guard (try? QwenRecognizer(source: source, profile: profile, session: session)) == nil else {
                throw AudioInputError("Qwen accepted a mismatched key or invalid Base URL.")
            }
        }
        for (key, expected) in [
            ("denied", "请检查 API Key"),
            ("workspace-denied", "请检查 Base URL 和工作空间权限"),
            ("empty", "未识别到语音。"),
            ("missing", "Qwen ASR response did not contain output.text."),
            ("oversized", "超过大小上限"),
        ] {
            let profile = CloudProfile(key: key, baseURL: Configuration.Source.payAsYouGo.defaultBaseURL)
            let recognizer = try QwenRecognizer(source: .payAsYouGo, profile: profile, session: session)
            do {
                _ = try await recognizer.recognize([-1, 0, 1])
            } catch let error as AudioInputError where error.message.contains(expected) && (key != "empty" || error.noSpeech) {
                continue
            }
            throw AudioInputError("Qwen fixture failed for \(key).")
        }

        for (key, expected) in [("deepseek-test", "测试成功。"), ("deepseek-busy", "HTTP 503"), ("deepseek-oversized", "超过大小上限")] {
            let recognizer = try DeepSeekRecognizer(key: key, session: session)
            do {
                let text = try await recognizer.recognize([-1, 0, 1])
                guard key == "deepseek-test", text == expected else {
                    throw AudioInputError("DeepSeek fixture returned the wrong text.")
                }
            } catch let error as AudioInputError where key != "deepseek-test" && error.message.contains(expected) {
                continue
            }
            if key != "deepseek-test" {
                throw AudioInputError("DeepSeek fixture failed for \(key).")
            }
        }

        let gemini = CloudProfile(key: "gemini-test", baseURL: Configuration.Source.gemini.defaultBaseURL)
        let recognize = try gemini.recognizer(for: .gemini, session: session)
        guard try await recognize([-1, 0, 1]) == "测试成功。" else {
            throw AudioInputError("Gemini fixture returned the wrong transcript.")
        }
        for (key, reason, noSpeech) in [
            ("gemini-empty", "未识别到语音", true),
            ("gemini-incomplete", "完整", false),
            ("gemini-denied", "HTTP 403", false),
        ] {
            let recognizer = try GeminiRecognizer(key: key, session: session)
            do {
                _ = try await recognizer.recognize([-1, 0, 1])
            } catch let error as AudioInputError where error.message.contains(reason) && error.noSpeech == noSpeech {
                continue
            }
            throw AudioInputError("Gemini fixture failed for \(key).")
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await GeminiRecognizer(key: gemini.key, session: session).recognize([-1, 0, 1])
        }
        do {
            _ = try await cancelled.value
            throw AudioInputError("Gemini accepted a cancelled recognition request.")
        } catch is CancellationError {}
    }
}

private final class QwenFixture: URLProtocol, @unchecked Sendable {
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
        let wav = Data([
            82, 73, 70, 70, 42, 0, 0, 0, 87, 65, 86, 69, 102, 109, 116, 32,
            16, 0, 0, 0, 1, 0, 1, 0, 128, 62, 0, 0, 0, 125, 0, 0, 2, 0, 16, 0,
            100, 97, 116, 97, 6, 0, 0, 0, 0, 128, 0, 0, 255, 127,
        ])
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        if authorization?.hasPrefix("Bearer deepseek-") == true {
            let prefix = "multipart/form-data; boundary="
            let contentType = request.value(forHTTPHeaderField: "Content-Type") ?? ""
            let boundary = String(contentType.dropFirst(prefix.count))
            let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
            guard request.url?.absoluteString == "https://api.deepseek.com/v1/tools/asr",
                  request.httpMethod == "POST", contentType.hasPrefix(prefix), !boundary.isEmpty,
                  body == Data(header.utf8) + wav + Data("\r\n--\(boundary)--\r\n".utf8) else {
                client?.urlProtocol(self, didFailWithError: AudioInputError("Unexpected DeepSeek multipart WAV request."))
                return
            }
            if authorization == "Bearer deepseek-oversized" {
                respond(status: 200, data: Data(repeating: 32, count: 128 * 1024 + 1))
                return
            }
            let busy = authorization == "Bearer deepseek-busy"
            respond(status: busy ? 503 : 200, json: busy ? "{}" : #"{"text":"测试成功。","duration_ms":1}"#)
            return
        }

        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let key = request.value(forHTTPHeaderField: "x-goog-api-key") {
            let audio = (payload?["input"] as? [[String: String]])?.first
            let configuration = payload?["generation_config"] as? [String: [String: [String: String]]]
            guard request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions",
                  request.httpMethod == "POST", authorization == nil, payload?["store"] as? Bool == false,
                  payload?["model"] as? String == "gemini-3.5-transcribe",
                  configuration == ["transcription_config": ["mode": ["type": "verbatim"]]],
                  audio == ["type": "audio", "mime_type": "audio/wav", "data": wav.base64EncodedString()] else {
                client?.urlProtocol(self, didFailWithError: AudioInputError("Unexpected Gemini request or WAV payload."))
                return
            }
            let (status, result) = switch key {
            case "gemini-empty": (200, #"{"status":"completed","steps":[]}"#)
            case "gemini-incomplete": (200, #"{"status":"incomplete","steps":[{"type":"model_output","content":[{"type":"text","text":"不完整"}]}]}"#)
            case "gemini-denied": (403, #"{"error":{"message":"not for display"}}"#)
            default: (200, #"{"status":"completed","steps":[{"type":"thought","content":[{"type":"text","text":"不应输出"}]},{"type":"model_output","content":[{"type":"text","text":"测试"},{"type":"text","text":"成功。"}]}]}"#)
            }
            respond(status: status, json: result)
            return
        }
        let input = payload?["input"] as? [String: Any]
        let messages = input?["messages"] as? [[String: Any]]
        let content = messages?.first?["content"] as? [[String: Any]]
        let audio = content?.first?["input_audio"] as? [String: String]
        let host = switch authorization {
        case "Bearer sk-sp-test-key": "token-plan.maas.qianwenaiapi.com"
        case "Bearer test-key": "example.cn-beijing.maas.aliyuncs.com"
        default: "maas.qianwenaiapi.com"
        }
        guard let url = request.url, url.host == host,
              url.path == "/api/v1/services/aigc/multimodal-generation/generation",
              request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "X-DashScope-SSE") == "disable",
              payload?["model"] as? String == "qwen-audio-3.0-asr-flash",
              content?.first?["type"] as? String == "input_audio",
              audio?["data"] == "data:audio/wav;base64,\(wav.base64EncodedString())" else {
            client?.urlProtocol(self, didFailWithError: AudioInputError("Unexpected Qwen request or WAV payload."))
            return
        }
        if authorization == "Bearer oversized" {
            respond(status: 200, data: Data(repeating: 32, count: 128 * 1024 + 1))
            return
        }
        let (status, result) = switch authorization {
        case "Bearer denied": (401, #"{"request_id":"check-id"}"#)
        case "Bearer workspace-denied": (403, #"{"code":"Endpoint.AccessDenied"}"#)
        case "Bearer empty": (200, #"{"output":{"text":" "}}"#)
        case "Bearer missing": (200, #"{"output":{}}"#)
        default: (200, #"{"output":{"text":"测试成功。"}}"#)
        }
        respond(status: status, json: result)
    }

    private func respond(status: Int, json: String) {
        respond(status: status, data: Data(json.utf8))
    }

    private func respond(status: Int, data: Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
