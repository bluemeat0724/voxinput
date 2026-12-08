import Foundation

struct GeminiRecognizer {
    static let defaultModel = "gemini-3.5-transcribe"

    private struct Response: Decodable {
        struct Step: Decodable {
            struct Part: Decodable {
                let type: String
                let text: String?
            }
            let type: String
            let content: [Part]?
        }
        let status: String
        let steps: [Step]?
    }

    private static let endpoint = URL(string: Configuration.geminiBaseURL + "/interactions")!

    private let key: String
    private let model: String
    private let session: URLSession

    init(key: String, model: String = Self.defaultModel, session: URLSession? = nil) throws {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AudioInputError("请输入有效的 Gemini API Key。")
        }
        guard model.utf8.count <= 128,
              model.range(of: #"\A[a-z0-9][a-z0-9.-]*\z"#, options: .regularExpression) != nil else {
            throw AudioInputError("Set GEMINI_ASR_MODELS to one model ID.")
        }
        self.key = key
        self.model = model
        self.session = session ?? .cloud30s
    }

    func recognize(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        guard !samples.isEmpty, samples.count <= AudioRecorder.sampleRate * AudioRecorder.maxSeconds else {
            throw AudioInputError("Gemini ASR 需要一段不超过 120 秒的音频。")
        }
        let body: [String: Any] = [
            "model": model,
            "input": [["type": "audio", "mime_type": "audio/wav",
                       "data": AudioRecorder.wav(samples).base64EncodedString()]],
            "store": false,
            "generation_config": ["transcription_config": ["mode": ["type": "verbatim"]]],
        ]
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        do {
            (data, _) = try await session.boundedBytes(
                for: request, limit: 128 * 1024,
                oversizedMessage: "Gemini 转写响应超过大小上限。",
                invalidResponseMessage: "Gemini ASR 返回了无效的响应。"
            ) { http in
                guard (200..<300).contains(http.statusCode) else {
                    let hint: InterfaceText = switch http.statusCode {
                    case 400, 404: "请检查音频格式和模型 ID。"
                    case 401, 403: "请检查 API Key 和模型访问权限。"
                    case 429: "请检查用量配额或稍后重试。"
                    default: "请检查服务状态后重试。"
                    }
                    throw AudioInputError("Gemini 转写失败（HTTP \(http.statusCode)）。\(hint)")
                }
            }
        } catch let error as URLError {
            try Task.checkCancellation()
            if error.code == .timedOut { throw AudioInputError("Gemini ASR 请求超时。") }
            throw AudioInputError("无法连接 Gemini ASR。请检查网络后重试。")
        }
        try Task.checkCancellation()
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.status == "completed",
              let steps = response.steps else {
            throw AudioInputError("Gemini ASR 未返回完整的转写结果。")
        }
        let text = steps.filter { $0.type == "model_output" }
            .flatMap { $0.content ?? [] }.filter { $0.type == "text" }.compactMap(\.text).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AudioInputError("未识别到语音。", reason: .noSpeech) }
        return text
    }
}
