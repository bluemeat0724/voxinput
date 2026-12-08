import Foundation

struct QwenRecognizer {
    static let defaultModel = "qwen-audio-3.0-asr-flash"

    private struct Response: Decodable {
        struct Output: Decodable { let text: String? }
        let output: Output?
        let request_id: String?
        let code: String?
    }

    private let key: String
    private let endpoint: URL
    private let model: String
    private let session: URLSession

    init(source: Configuration.Source, profile: CloudProfile, model: String = Self.defaultModel,
         session: URLSession? = nil) throws {
        let key = profile.key
        guard !key.isEmpty,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AudioInputError("请输入有效的千问 API Key。")
        }
        guard (source == .plan || source == .payAsYouGo), (source == .plan) == key.hasPrefix("sk-sp-") else {
            throw AudioInputError("API Key 与所选计费方式不匹配。Token Plan Key 以 sk-sp- 开头。")
        }
        guard var base = URLComponents(string: profile.baseURL), base.scheme?.lowercased() == "https",
              let host = base.host, !host.isEmpty, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil,
              ["/api/v1", "/api/v1/", "/compatible-mode/v1", "/compatible-mode/v1/"].contains(base.percentEncodedPath) else {
            throw AudioInputError("请输入以 /api/v1 或 /compatible-mode/v1 结尾的 HTTPS Base URL。")
        }
        if let port = base.port, port != 443 {
            throw AudioInputError("请使用官方千问 HTTPS 端点（443 端口）。")
        }
        guard Configuration.Source.isOfficialQwenHost(host, isPlan: source == .plan) else {
            throw AudioInputError("Base URL 与所选计费方式不匹配。请使用该计费方式的官方千问端点。")
        }
        base.path = "/api/v1/services/aigc/multimodal-generation/generation"
        guard let endpoint = base.url else { throw AudioInputError("Base URL 无效。") }
        guard !model.isEmpty, model.utf8.allSatisfy({
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
        }) else {
            throw AudioInputError("Set DASHSCOPE_ASR_MODELS to one model ID.")
        }
        self.key = key
        self.model = model
        self.endpoint = endpoint
        self.session = session ?? .cloud15s
    }

    func recognize(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        guard !samples.isEmpty, samples.count <= AudioRecorder.sampleRate * AudioRecorder.maxSeconds else {
            throw AudioInputError("Qwen requires between one sample and 120 seconds of audio.")
        }
        let audio = "data:audio/wav;base64,\(AudioRecorder.wav(samples).base64EncodedString())"
        let content = ["type": "input_audio", "input_audio": ["data": audio]] as [String: Any]
        let body: [String: Any] = [
            "model": model,
            "input": ["messages": [["role": "user", "content": [content]]]],
            "parameters": ["format": "wav", "sample_rate": AudioRecorder.sampleRate],
        ]
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("disable", forHTTPHeaderField: "X-DashScope-SSE")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let http: HTTPURLResponse
        do {
            (data, http) = try await session.boundedBytes(
                for: request, limit: 128 * 1024,
                oversizedMessage: "千问转写响应超过大小上限。",
                invalidResponseMessage: "Qwen did not return an HTTP response."
            )
        } catch let error as URLError {
            try Task.checkCancellation()
            switch error.code {
            case .timedOut: throw AudioInputError("千问请求超时。请重试。")
            case .notConnectedToInternet, .networkConnectionLost:
                throw AudioInputError("网络连接中断。请检查网络后重试。")
            default: throw AudioInputError("无法连接千问（\(error.code.rawValue)）。请检查网络和 Base URL。")
            }
        }
        try Task.checkCancellation()
        let result = try? JSONDecoder().decode(Response.self, from: data)
        let requestID = result?.request_id ?? http.value(forHTTPHeaderField: "x-request-id")
        let context = if let requestID, !requestID.contains(key),
                         requestID.range(of: #"\A[a-zA-Z0-9_-]{1,128}\z"#, options: .regularExpression) != nil {
            " (request \(requestID))"
        } else { "" }
        guard (200..<300).contains(http.statusCode) else {
            let hint: InterfaceText = switch (http.statusCode, result?.code) {
            case (401, _): "请检查 API Key。"
            case (403, "Endpoint.AccessDenied"): "当前 Key 无权访问该端点。请检查 Base URL 和工作空间权限。"
            case (403, _): "当前 Key 无权使用此服务。请检查计费方式和服务权限。"
            case (429, _): "请求过多或额度不足。请检查用量后重试。"
            default: "请检查 Base URL 或稍后重试。"
            }
            throw AudioInputError("千问转写失败（HTTP \(http.statusCode)）\(context)。\(hint)")
        }
        guard let text = result?.output?.text else {
            throw AudioInputError("Qwen ASR response did not contain output.text\(context).")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AudioInputError("未识别到语音。", reason: .noSpeech)
        }
        return text
    }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirect()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension URLSession {
    static let cloud15s = makeStatelessCloudSession(requestTimeout: 15, resourceTimeout: 15)
    static let cloud30s = makeStatelessCloudSession(requestTimeout: 30, resourceTimeout: 30)
    static let cloud60s120s = makeStatelessCloudSession(requestTimeout: 60, resourceTimeout: 120)

    private static func makeStatelessCloudSession(requestTimeout: TimeInterval,
                                                  resourceTimeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    func boundedBytes(for request: URLRequest, limit: Int,
                      oversizedMessage: InterfaceText,
                      invalidResponseMessage: InterfaceText,
                      validateStatus: ((HTTPURLResponse) throws -> Void)? = nil) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await bytes(for: request, delegate: NoRedirect.shared)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw AudioInputError(invalidResponseMessage)
        }
        try validateStatus?(http)
        guard response.expectedContentLength <= limit else {
            throw AudioInputError(oversizedMessage)
        }
        var collected = Data()
        if response.expectedContentLength > 0 {
            collected.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard collected.count < limit else {
                throw AudioInputError(oversizedMessage)
            }
            collected.append(byte)
        }
        return (collected, http)
    }
}
