import CSherpaOnnx
import Foundation
import os

struct AudioInputError: LocalizedError {
    enum Reason { case failure, microphone, accessibility, noSpeech }

    let text: InterfaceText
    let reason: Reason
    var message: String { text.string }
    var noSpeech: Bool { reason == .noSpeech }
    var errorDescription: String? { message }

    init(_ text: InterfaceText, reason: Reason = .failure) {
        self.text = text
        self.reason = reason
    }
}

actor LocalRecognizer {
    private final class Model {
        let handle: OpaquePointer
        let useITN: Bool

        init(kind: LocalModel, directory: URL, useITN: Bool) throws {
            self.useITN = useITN
            guard kind.isInstalled(in: directory) else {
                throw AudioInputError("本地模型尚未安装。请在「模型服务」中下载\(kind.title)。")
            }
            var config = SherpaOnnxOfflineRecognizerConfig()
            config.feat_config.sample_rate = Int32(AudioRecorder.sampleRate)
            config.feat_config.feature_dim = 80
            config.model_config.num_threads = 2
            let handle: OpaquePointer? = "greedy_search".withCString { method in
                config.decoding_method = method
                switch kind {
                case .senseVoiceCoreML:
                    return nil
                case .senseVoice:
                    config.model_config.sense_voice.use_itn = useITN ? 1 : 0
                    return directory.appendingPathComponent("model.int8.onnx").path.withCString { model in
                        directory.appendingPathComponent("tokens.txt").path.withCString { tokens in
                            "auto".withCString { language in
                                config.model_config.sense_voice.model = model
                                config.model_config.sense_voice.language = language
                                config.model_config.tokens = tokens
                                return SherpaOnnxCreateOfflineRecognizer(&config)
                            }
                        }
                    }
                case .qwen3:
                    // Leave room for audio and generated text at the app's 120-second recording limit.
                    config.model_config.qwen3_asr.max_total_len = 3072
                    config.model_config.qwen3_asr.max_new_tokens = 1024
                    config.model_config.qwen3_asr.temperature = 0.000001
                    config.model_config.qwen3_asr.top_p = 0.8
                    config.model_config.qwen3_asr.seed = 42
                    return directory.appendingPathComponent("conv_frontend.onnx").path.withCString { frontend in
                        directory.appendingPathComponent("encoder.int8.onnx").path.withCString { encoder in
                            directory.appendingPathComponent("decoder.int8.onnx").path.withCString { decoder in
                                directory.appendingPathComponent("tokenizer").path.withCString { tokenizer in
                                    config.model_config.qwen3_asr.conv_frontend = frontend
                                    config.model_config.qwen3_asr.encoder = encoder
                                    config.model_config.qwen3_asr.decoder = decoder
                                    config.model_config.qwen3_asr.tokenizer = tokenizer
                                    return SherpaOnnxCreateOfflineRecognizer(&config)
                                }
                            }
                        }
                    }
                }
            }
            guard let handle else { throw AudioInputError("无法加载\(kind.title)。") }
            self.handle = handle
        }

        deinit {
            SherpaOnnxDestroyOfflineRecognizer(handle)
        }
    }

    private let kind: LocalModel
    private let directory: URL
    private var model: Model?
    private let coreML: SenseVoiceCoreML
    private var preparation: Task<Void, Never>?
    private var activePredictions = 0
    private var coreMLPrepared = false
    private let fallbackDirectory: URL
    private var coreMLFailed = false
    private let log = Logger(subsystem: "local.audio-input", category: "recognition")

    private(set) var lastModel: LocalModel?

    init(kind: LocalModel, directory: URL, fallbackDirectory: URL = LocalModel.senseVoice.defaultDirectory) {
        self.kind = kind
        self.directory = directory
        self.fallbackDirectory = fallbackDirectory
        coreML = SenseVoiceCoreML(directory: directory)
    }

    func needsPreparation() -> Bool {
        if preparation != nil { return true }
        return kind == .senseVoiceCoreML && !coreMLPrepared && !coreMLFailed && kind.isInstalled(in: directory)
    }

    var hasONNXFallback: Bool {
        kind == .senseVoiceCoreML && LocalModel.senseVoice.isInstalled(in: fallbackDirectory)
    }

    /// Waits for an in-flight Core ML preparation while allowing the caller to cancel
    /// immediately (for example via Esc) without aborting the background compilation.
    func waitForPreparation() async throws {
        try Task.checkCancellation()
        guard let task = prepare() else { return }
        try await Self.awaitCancellably(task)
    }

    /// Returns false only on timeout. The caller owns cancellation and the task's result.
    @discardableResult
    static func awaitCancellably<T, E>(_ task: Task<T, E>, timeout: Duration? = nil) async throws -> Bool {
        try Task.checkCancellation()
        // A task group would wait for synchronous Core ML compilation even after cancellation.
        let (completion, signal) = AsyncStream<Void>.makeStream()
        Task {
            _ = await task.result
            signal.yield(())
        }
        let timer = timeout.map { delay in
            Task {
                try await Task.sleep(for: delay)
                signal.finish()
            }
        }
        defer { timer?.cancel() }
        var events = completion.makeAsyncIterator()
        let finished = await events.next() != nil
        try Task.checkCancellation()
        return finished
    }

    @discardableResult
    func prepare() -> Task<Void, Never>? {
        if let preparation { return preparation }
        guard kind == .senseVoiceCoreML, !coreMLPrepared, !coreMLFailed, kind.isInstalled(in: directory) else { return nil }
        let task = Task(priority: .utility) {
            let start = ProcessInfo.processInfo.systemUptime
            defer { preparation = nil }
            do {
                try await coreML.prepare()
                coreMLPrepared = true
                let seconds = ProcessInfo.processInfo.systemUptime - start
                log.info("Core ML ready in \(seconds, format: .fixed(precision: 3), privacy: .public) s.")
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                coreMLFailed = true
                log.error("Core ML preparation failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        preparation = task
        return task
    }

    func recognize(_ samples: [Float], useITN: Bool = true) async throws -> String {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw AudioInputError("No audio to recognize.") }
        guard kind == .senseVoiceCoreML else {
            return try recognizeONNX(samples, kind: kind, directory: directory, useITN: kind.supportsITN && useITN)
        }
        let busy = preparation != nil || activePredictions > 0
        if #available(macOS 14, *), !coreMLFailed, coreMLPrepared || kind.isInstalled(in: directory),
           !busy || !hasONNXFallback {
            // A timed-out prediction can still occupy the Core ML actor until compilation finishes.
            activePredictions += 1
            let prediction = Task {
                defer { activePredictions -= 1 }
                return try await coreML.recognize(samples, useITN: useITN)
            }
            defer { prediction.cancel() }
            let finished = try await Self.awaitCancellably(prediction, timeout: .seconds(1))
            if !finished, hasONNXFallback {
                log.notice("Core ML prediction exceeded 1 s, trying SenseVoice ONNX.")
                do {
                    return try recognizeONNX(samples, kind: .senseVoice, directory: fallbackDirectory, useITN: useITN)
                } catch {
                    try Task.checkCancellation()
                    log.error("SenseVoice ONNX fallback failed, waiting for Core ML.")
                }
            }
            if !finished { try await Self.awaitCancellably(prediction) }
            do {
                let text = try await prediction.value
                try Task.checkCancellation()
                coreMLPrepared = true
                lastModel = .senseVoiceCoreML
                return text
            } catch {
                try Task.checkCancellation()
                guard finished, hasONNXFallback else { throw error }
                coreMLFailed = true
                log.error("Core ML failed, using SenseVoice ONNX: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard hasONNXFallback else {
            throw AudioInputError("请在「模型服务」中下载 SenseVoice Core ML 或 SenseVoice ONNX。")
        }
        if lastModel != .senseVoice { log.info("Using SenseVoice ONNX fallback.") }
        return try recognizeONNX(samples, kind: .senseVoice, directory: fallbackDirectory, useITN: useITN)
    }

    private func recognizeONNX(_ samples: [Float], kind: LocalModel, directory: URL, useITN: Bool) throws -> String {
        if model?.useITN != useITN {
            model = nil
            model = try Model(kind: kind, directory: directory, useITN: useITN)
        }
        try Task.checkCancellation()
        guard let model, let stream = SherpaOnnxCreateOfflineStream(model.handle) else {
            throw AudioInputError("Could not create a local recognition stream.")
        }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(AudioRecorder.sampleRate), samples, Int32(samples.count))
        SherpaOnnxDecodeOfflineStream(model.handle, stream)
        try Task.checkCancellation()
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else {
            throw AudioInputError("The local recognizer returned no result.")
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        lastModel = kind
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
