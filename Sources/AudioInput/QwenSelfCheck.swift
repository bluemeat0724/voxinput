import Foundation

extension QwenRecognizer {
    static func selfCheck() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QwenFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let plan = QwenProfile(key: "sk-sp-test-key",
                               baseURL: "https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1")
        let pay = QwenProfile(key: "test-key",
                              baseURL: "https://example.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/")
        for (source, profile) in [(Configuration.Source.plan, plan), (.payAsYouGo, pay)] {
            let recognizer = try QwenRecognizer(source: source, profile: profile, session: session)
            let text = try await recognizer.recognize([-1, 0, 1])
            guard text == "测试成功。" else { throw AudioInputError("Qwen fixture returned the wrong text.") }
        }
        for (source, profile) in [
            (Configuration.Source.payAsYouGo, plan), (.plan, pay),
            (.plan, QwenProfile(key: plan.key, baseURL: pay.baseURL)),
            (.payAsYouGo, QwenProfile(key: pay.key, baseURL: plan.baseURL)),
            (.payAsYouGo, QwenProfile(key: pay.key, baseURL: pay.baseURL + "?key=not-allowed")),
        ] {
            guard (try? QwenRecognizer(source: source, profile: profile, session: session)) == nil else {
                throw AudioInputError("Qwen accepted a mismatched key or invalid Base URL.")
            }
        }
        for (key, expected) in [
            ("denied", "请检查 API Key"),
            ("workspace-denied", "请检查 Base URL 和工作空间权限"),
            ("empty", "No speech was recognized."),
            ("missing", "Qwen ASR response did not contain output.text."),
        ] {
            let profile = QwenProfile(key: key, baseURL: Configuration.Source.payAsYouGo.defaultBaseURL)
            let recognizer = try QwenRecognizer(source: .payAsYouGo, profile: profile, session: session)
            do {
                _ = try await recognizer.recognize([-1, 0, 1])
            } catch let error as AudioInputError where error.message.contains(expected) {
                continue
            }
            throw AudioInputError("Qwen fixture failed for \(key).")
        }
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
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let input = payload?["input"] as? [String: Any]
        let messages = input?["messages"] as? [[String: Any]]
        let content = messages?.first?["content"] as? [[String: Any]]
        let audio = content?.first?["input_audio"] as? [String: String]
        let wav = Data([
            82, 73, 70, 70, 42, 0, 0, 0, 87, 65, 86, 69, 102, 109, 116, 32,
            16, 0, 0, 0, 1, 0, 1, 0, 128, 62, 0, 0, 0, 125, 0, 0, 2, 0, 16, 0,
            100, 97, 116, 97, 6, 0, 0, 0, 0, 128, 0, 0, 255, 127,
        ])
        let authorization = request.value(forHTTPHeaderField: "Authorization")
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
        let (status, result) = switch authorization {
        case "Bearer denied": (401, #"{"request_id":"check-id"}"#)
        case "Bearer workspace-denied": (403, #"{"code":"Endpoint.AccessDenied"}"#)
        case "Bearer empty": (200, #"{"output":{"text":" "}}"#)
        case "Bearer missing": (200, #"{"output":{}}"#)
        default: (200, #"{"output":{"text":"测试成功。"}}"#)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
