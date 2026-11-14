import Foundation

struct DeepSeekRecognizer {
    private struct Response: Decodable { let text: String }

    private let key: String
    private let session: URLSession

    init(key: String, session: URLSession? = nil) throws {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AudioInputError("请输入有效的 DeepSeek API Key。")
        }
        self.key = key
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        self.session = session ?? URLSession(configuration: configuration)
    }

    func recognize(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        guard !samples.isEmpty, samples.count <= AudioRecorder.sampleRate * 120 else {
            throw AudioInputError("DeepSeek ASR 需要一段不超过 120 秒的音频。")
        }
        let boundary = UUID().uuidString
        let header = "--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n"
            + "Content-Type: audio/wav\r\n\r\n"
        var body = Data(header.utf8)
        body.append(AudioRecorder.wav(samples))
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)

        var request = URLRequest(url: URL(string: "https://api.deepseek.com/v1/tools/asr")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirect())
        } catch let error as URLError {
            try Task.checkCancellation()
            if error.code == .timedOut { throw AudioInputError("DeepSeek ASR 请求超时。请重试。") }
            throw AudioInputError("无法连接 DeepSeek ASR。请检查网络后重试。")
        }
        guard let http = response as? HTTPURLResponse else {
            throw AudioInputError("DeepSeek ASR 返回了无效的响应。")
        }
        guard (200..<300).contains(http.statusCode) else {
            let hint = switch http.statusCode {
            case 400: "服务未接受音频格式。"
            case 401, 403: "请检查 API Key 和服务权限。"
            case 402: "请检查账户余额。"
            case 408, 504: "请求超时，请重试。"
            case 413: "请缩短录音后重试。"
            case 429, 503: "请稍后重试。"
            default: "请检查服务状态或重试。"
            }
            throw AudioInputError("DeepSeek 转写失败（HTTP \(http.statusCode)）。\(hint)")
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: data) else {
            throw AudioInputError("DeepSeek ASR 响应缺少转写文本。")
        }
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AudioInputError("未识别到语音。", noSpeech: true)
        }
        return result.text
    }
}
