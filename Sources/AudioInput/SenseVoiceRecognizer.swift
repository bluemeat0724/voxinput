import CSherpaOnnx
import Foundation

struct AudioInputError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

actor SenseVoiceRecognizer {
    private final class Model {
        let handle: OpaquePointer
        let useITN: Bool

        init(directory: URL, useITN: Bool) throws {
            self.useITN = useITN
            let model = directory.appendingPathComponent("model.int8.onnx").path
            let tokens = directory.appendingPathComponent("tokens.txt").path
            guard SenseVoiceModel.isInstalled(in: directory) else {
                throw AudioInputError("本地模型尚未安装。请在服务设置中下载 SenseVoice Small。")
            }
            var config = SherpaOnnxOfflineRecognizerConfig()
            config.feat_config.sample_rate = Int32(AudioRecorder.sampleRate)
            config.feat_config.feature_dim = 80
            config.model_config.num_threads = 2
            config.model_config.sense_voice.use_itn = useITN ? 1 : 0
            let handle = model.withCString { modelPath in
                tokens.withCString { tokensPath in
                    "auto".withCString { language in
                        "greedy_search".withCString { method in
                            config.model_config.sense_voice.model = modelPath
                            config.model_config.sense_voice.language = language
                            config.model_config.tokens = tokensPath
                            config.decoding_method = method
                            return SherpaOnnxCreateOfflineRecognizer(&config)
                        }
                    }
                }
            }
            guard let handle else { throw AudioInputError("Could not load SenseVoice.") }
            self.handle = handle
        }

        deinit {
            SherpaOnnxDestroyOfflineRecognizer(handle)
        }
    }

    private let directory: URL
    private var model: Model?

    init(directory: URL) {
        self.directory = directory
    }

    func recognize(_ samples: [Float], useITN: Bool = true) throws -> String {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw AudioInputError("No audio to recognize.") }
        if model?.useITN != useITN {
            model = nil
            model = try Model(directory: directory, useITN: useITN)
        }
        try Task.checkCancellation()
        guard let model, let stream = SherpaOnnxCreateOfflineStream(model.handle) else {
            throw AudioInputError("Could not create a SenseVoice stream.")
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(AudioRecorder.sampleRate), samples, Int32(samples.count))
        SherpaOnnxDecodeOfflineStream(model.handle, stream)
        try Task.checkCancellation()
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else {
            throw AudioInputError("SenseVoice returned no result.")
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        return result.pointee.text.map { String(cString: $0) } ?? ""
    }

    static func readWAV(_ path: String) throws -> [Float] {
        guard let wave = SherpaOnnxReadWave(path) else {
            throw AudioInputError("Could not read the WAV file.")
        }
        defer { SherpaOnnxFreeWave(wave) }
        guard wave.pointee.sample_rate == Int32(AudioRecorder.sampleRate), wave.pointee.num_samples > 0,
              let samples = wave.pointee.samples else {
            throw AudioInputError("Use a nonempty 16 kHz mono PCM WAV.")
        }
        return Array(UnsafeBufferPointer(start: samples, count: Int(wave.pointee.num_samples)))
    }
}
