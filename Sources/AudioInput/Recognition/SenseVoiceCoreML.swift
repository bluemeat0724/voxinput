import Accelerate
import CoreML
import Foundation

actor SenseVoiceCoreML {
    private let directory: URL
    private var models: (preprocessor: MLModel, encoder: MLModel, vocabulary: [String])?
    private static let maxSamples = 30 * AudioRecorder.sampleRate

    init(directory: URL) { self.directory = directory }

    func prepare() throws {
        _ = try recognize([Float](repeating: 0, count: AudioRecorder.sampleRate), useITN: true)
    }

    private func load() throws -> (preprocessor: MLModel, encoder: MLModel, vocabulary: [String]) {
        if let models { return models }
        let data = try Data(contentsOf: directory.appendingPathComponent("vocab.json"))
        let vocabulary = try JSONDecoder().decode([String].self, from: data)
        guard vocabulary.count == 25_055 else { throw AudioInputError("Core ML 模型词表无效。") }
        let cpu = MLModelConfiguration()
        cpu.computeUnits = .cpuOnly
        let preprocessor = try MLModel(contentsOf: directory.appendingPathComponent("SenseVoicePreprocessor.mlmodelc"),
                                   configuration: cpu)
        let neuralEngine = MLModelConfiguration()
        neuralEngine.computeUnits = .cpuAndNeuralEngine
        let encoder = try MLModel(contentsOf: directory.appendingPathComponent("SenseVoiceSmall_int8.mlmodelc"),
                              configuration: neuralEngine)
        let loaded = (preprocessor, encoder, vocabulary)
        models = loaded
        return loaded
    }

    func recognize(_ samples: [Float], useITN: Bool) throws -> String {
        try Task.checkCancellation()
        let (preprocessor, encoder, vocabulary) = try load()
        var parts: [String] = []
        var start = 0
        while start < samples.count {
            try Task.checkCancellation()
            let end = Self.segmentEnd(samples, from: start)
            let text = try Self.transcribe(samples[start..<end], useITN: useITN,
                                            preprocessor: preprocessor, encoder: encoder, vocabulary: vocabulary)
            if !text.isEmpty {
                if let last = parts.last?.last, let first = text.first, last.isASCII, first.isASCII,
                   (last.isLetter || last.isNumber) && (first.isLetter || first.isNumber) {
                    parts.append(" ")
                }
                parts.append(text)
            }
            start = end
        }
        try Task.checkCancellation()
        return parts.joined()
    }

    private static func segmentEnd(_ samples: [Float], from start: Int) -> Int {
        let limit = min(start + maxSamples, samples.count)
        guard limit < samples.count else { return limit }
        // ponytail: use the quietest 20 ms near the cut. Add VAD boundaries if splits cut speech regularly.
        let window = AudioRecorder.sampleRate / 50
        let searchStart = limit - 2 * AudioRecorder.sampleRate
        var bestEnd = limit
        var lowestEnergy = Float.infinity
        for end in stride(from: limit, through: searchStart + window, by: -window) {
            let energy = samples[(end - window)..<end].reduce(Float.zero) { $0 + $1 * $1 }
            if energy < lowestEnergy {
                lowestEnergy = energy
                bestEnd = end
            }
        }
        return bestEnd
    }

    static func selfCheck() throws {
        let count = AudioRecorder.maxSeconds * AudioRecorder.sampleRate
        var samples = [Float](repeating: 1, count: count)
        let quietStart = maxSamples - AudioRecorder.sampleRate
        samples.replaceSubrange(quietStart..<(quietStart + 320), with: repeatElement(0, count: 320))
        var offset = segmentEnd(samples, from: 0)
        guard offset == quietStart + 320 else { throw AudioInputError("Core ML did not split at the quiet window.") }
        while offset < count {
            let end = segmentEnd(samples, from: offset)
            guard end > offset, end - offset <= maxSamples, end <= count else {
                throw AudioInputError("Core ML segments did not cover the recording.")
            }
            offset = end
        }
    }

    private static func transcribe(_ samples: ArraySlice<Float>, useITN: Bool,
                                   preprocessor: MLModel, encoder: MLModel, vocabulary: [String]) throws -> String {
        let n = max(samples.count, 3_200)
        let waveform = try MLMultiArray(shape: [1, NSNumber(value: n)], dataType: .float32)
        var scale: Float = 32_768
        let input = waveform.dataPointer.assumingMemoryBound(to: Float.self)
        memset(input, 0, n * MemoryLayout<Float>.stride)
        samples.withUnsafeBufferPointer { buffer in
            vDSP_vsmul(buffer.baseAddress!, 1, &scale, input, 1, vDSP_Length(buffer.count))
        }
        let audio = try MLDictionaryFeatureProvider(dictionary: ["waveform": waveform])
        guard let features = try preprocessor.prediction(from: audio).featureValue(for: "features")?.multiArrayValue,
              features.shape.count == 3, features.shape[0] == 1, features.shape[2] == 560 else {
            throw AudioInputError("Core ML 返回了无效的音频特征。")
        }
        let frames = features.shape[1].intValue
        guard let bucket = [128, 256, 512, 1024, 1800].first(where: { $0 >= frames }),
              features.strides[1].intValue == 560, features.strides[2] == 1 else {
            throw AudioInputError("Core ML 音频特征超出支持范围。")
        }
        let speech = try MLMultiArray(shape: [1, NSNumber(value: bucket), 560], dataType: .float32)
        memset(speech.dataPointer, 0, speech.count * MemoryLayout<Float>.stride)
        if features.dataType == .float32 {
            memcpy(speech.dataPointer, features.dataPointer, frames * 560 * MemoryLayout<Float>.stride)
        } else {
            let buffer = speech.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<(frames * 560) { buffer[i] = features[i].floatValue }
        }
        let lengths = try MLMultiArray(shape: [1], dataType: .int32)
        lengths[0] = NSNumber(value: frames)
        let language = try MLMultiArray(shape: [1], dataType: .int32)
        language[0] = 0
        let textnorm = try MLMultiArray(shape: [1], dataType: .int32)
        textnorm[0] = useITN ? 14 : 15
        let featuresInput = try MLDictionaryFeatureProvider(dictionary: [
            "speech": speech, "speech_lengths": lengths, "language": language, "textnorm": textnorm,
        ])
        guard let logits = try encoder.prediction(from: featuresInput).featureValue(for: "ctc_logits")?.multiArrayValue,
              logits.shape.count == 3, logits.shape[0] == 1, logits.shape[1].intValue >= frames + 4,
              logits.strides[2] == 1, logits.shape[2].intValue == vocabulary.count,
              logits.dataType == .float32 || logits.dataType == .float16 else {
            throw AudioInputError("Core ML 返回了无效的识别结果。")
        }
        let width = vocabulary.count
        let values = logits.dataPointer.assumingMemoryBound(to: Float.self)
        var row = [Float](repeating: 0, count: width)
        var previous = -1
        var pieces: [String] = []
        for frame in 0..<(frames + 4) {
            var best: Float = 0
            var index: vDSP_Length = 0
            let offset = frame * logits.strides[1].intValue
            if logits.dataType == .float32 {
                vDSP_maxvi(values.advanced(by: offset), 1, &best, &index, vDSP_Length(width))
            } else {
                let halves = logits.dataPointer.assumingMemoryBound(to: Float16.self).advanced(by: offset)
                for i in 0..<width { row[i] = Float(halves[i]) }
                vDSP_maxvi(row, 1, &best, &index, vDSP_Length(width))
            }
            guard best.isFinite else { throw AudioInputError("Core ML 返回了无效的识别分数。") }
            if index != 0 && Int(index) != previous { pieces.append(vocabulary[Int(index)]) }
            previous = Int(index)
        }
        return pieces.joined().replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
