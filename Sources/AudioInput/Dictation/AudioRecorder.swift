import AVFoundation
import Foundation

@MainActor
final class AudioRecorder {
    nonisolated static let sampleRate = 16_000
    nonisolated static let maxSeconds = 120
    private var engine: AVAudioEngine?
    private var capture: Capture?
    private var tappedInput: AVAudioInputNode?
    private var deviceChange: (any NSObjectProtocol)?
    private var recordingID: UUID?
    private var recovery: Task<Void, Never>?
    private var restarts = 0

    func start(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        let engine = AVAudioEngine()
        let capture = Capture()
        self.engine = engine
        self.capture = capture
        let id = UUID()
        recordingID = id
        restarts = 0
        deviceChange = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // AVAudioEngine can post on an internal queue; return before touching its graph.
            Task { @MainActor in
                guard let self, self.recordingID == id, self.recovery == nil else { return }
                self.recovery = Task { await self.recover(interrupted: interrupted) }
            }
        }
        do { try startEngine(engine, capture: capture) }
        catch {
            _ = stop()
            throw error
        }
    }

    private func startEngine(_ engine: AVAudioEngine, capture: Capture) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioInputError("没有可用的麦克风输入。", reason: .microphone)
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: nil) { @Sendable buffer, _ in
            capture.append(buffer)
        }
        tappedInput = input
        try engine.start()
    }

    private func recover(interrupted: @MainActor @Sendable () -> Void) async {
        guard !Task.isCancelled, let engine, let capture else { return }
        while !engine.isRunning, restarts < 3 {
            // ponytail: bounded retries while Bluetooth settles; a longer outage ends this take.
            restarts += 1
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return }
            guard !Task.isCancelled else { return }
            if engine.isRunning { break }
            engine.stop()
            tappedInput?.removeTap(onBus: 0)
            tappedInput = nil
            do { try startEngine(engine, capture: capture) }
            catch { continue }
        }
        recovery = nil
        if !engine.isRunning { interrupted() }
    }

    func stop() -> [Float] {
        recordingID = nil
        recovery?.cancel()
        recovery = nil
        if let deviceChange { NotificationCenter.default.removeObserver(deviceChange) }
        deviceChange = nil
        engine?.stop()
        tappedInput?.removeTap(onBus: 0)
        tappedInput = nil
        engine = nil
        let samples = capture?.finish() ?? []
        capture = nil
        return samples
    }

    nonisolated static func wav(_ samples: [Float]) -> Data {
        let dataBytes = samples.count * 2
        precondition(dataBytes <= Int(UInt32.max - 36), "WAV payload exceeds 32-bit RIFF size limit.")
        let byteCount = UInt32(dataBytes)
        let sampleRate = UInt32(AudioRecorder.sampleRate)
        var wav = Data(count: 44 + dataBytes)
        wav.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            func writeASCII(_ text: StaticString) {
                text.withUTF8Buffer { buffer in
                    base.advanced(by: offset).copyMemory(from: buffer.baseAddress!, byteCount: buffer.count)
                    offset += buffer.count
                }
            }
            func writeLE<T: FixedWidthInteger>(_ value: T) {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { buffer in
                    base.advanced(by: offset).copyMemory(from: buffer.baseAddress!, byteCount: buffer.count)
                    offset += buffer.count
                }
            }
            writeASCII("RIFF")
            writeLE(36 + byteCount)
            writeASCII("WAVEfmt ")
            writeLE(UInt32(16))
            writeLE(UInt16(1))
            writeLE(UInt16(1))
            writeLE(sampleRate)
            writeLE(sampleRate * 2)
            writeLE(UInt16(2))
            writeLE(UInt16(16))
            writeASCII("data")
            writeLE(byteCount)
            let pcm = base.advanced(by: offset).assumingMemoryBound(to: Int16.self)
            samples.withUnsafeBufferPointer { buffer in
                for index in 0..<buffer.count {
                    let sample = buffer[index]
                    let clipped = sample.isFinite ? min(1, max(-1, sample)) : 0
                    pcm[index] = Int16(clamping: Int((clipped * 32_768).rounded())).littleEndian
                }
            }
        }
        return wav
    }

    nonisolated static func selfCheck() throws {
        let capture = Capture()
        for (rate, value) in [(16_000.0, Float(0.25)), (48_000.0, Float(-0.25))] {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let count = AVAudioFrameCount(rate / 10)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
            buffer.frameLength = count
            buffer.floatChannelData![0].update(repeating: value, count: Int(count))
            capture.append(buffer)
        }
        let samples = capture.finish()
        guard samples.prefix(1600).count == 1600,
              samples.prefix(1600).allSatisfy({ $0 > 0.2 }),
              samples.dropFirst(1600).contains(where: { $0 < -0.2 }),
              capture.finish().isEmpty else {
            throw AudioInputError("A microphone format change lost captured audio or retained finished samples.")
        }

        // Reuse output buffer across shrinking/growing frames without leaking stale frames.
        let reused = Capture()
        let f16 = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        let large = AVAudioPCMBuffer(pcmFormat: f16, frameCapacity: 1600)!
        large.frameLength = 1600
        large.floatChannelData![0].update(repeating: 0.5, count: 1600)
        let small = AVAudioPCMBuffer(pcmFormat: f16, frameCapacity: 400)!
        small.frameLength = 400
        small.floatChannelData![0].update(repeating: -0.5, count: 400)
        reused.append(large)
        reused.append(small)
        let reusedSamples = reused.finish()
        guard reusedSamples.count == 2000,
              reusedSamples.prefix(1600).allSatisfy({ $0 > 0.4 }),
              reusedSamples.suffix(400).allSatisfy({ $0 < -0.4 }) else {
            throw AudioInputError("Reused conversion buffer produced incorrect frame count or stale samples.")
        }

        let full = Capture()
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        let second = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate))!
        second.frameLength = AVAudioFrameCount(sampleRate)
        second.floatChannelData![0].update(repeating: 0.25, count: sampleRate)
        for _ in 0...maxSeconds { full.append(second) }
        guard full.finish().count == maxSeconds * sampleRate else {
            throw AudioInputError("Recording capture did not stop at 120 seconds.")
        }

        // Verify WAV header, clipping, rounding, and non-finite sample handling.
        let encoded = wav([-2, -1, 0, 0.5, 1, 2, .nan, .infinity, -.infinity])
        guard encoded.count == 44 + 9 * 2,
              String(decoding: encoded.prefix(4), as: UTF8.self) == "RIFF",
              String(decoding: encoded.subdata(in: 8..<16), as: UTF8.self) == "WAVEfmt ",
              String(decoding: encoded.subdata(in: 36..<40), as: UTF8.self) == "data" else {
            throw AudioInputError("WAV header encoding produced an invalid RIFF structure.")
        }
        let pcm = encoded.dropFirst(44).withUnsafeBytes { raw in
            (0..<9).map { Int16(littleEndian: raw.load(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
        let expectedPCM: [Int16] = [-32_768, -32_768, 0, 16_384, 32_767, 32_767, 0, 0, 0]
        guard pcm == expectedPCM else {
            throw AudioInputError("WAV PCM samples did not match expected clipping and rounding.")
        }
    }

    private final class Capture: @unchecked Sendable {
        // The tap and stop path share only this lock-protected buffer and converter.
        private let lock = NSLock()
        private var converter: AVAudioConverter?
        private var outputBuffer: AVAudioPCMBuffer?
        private let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        private let limit = sampleRate * maxSeconds
        private var samples: [Float] = []
        private var finished = false

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.withLock {
                guard !finished, samples.count < limit, buffer.frameLength > 0 else { return }
                let inputRate = buffer.format.sampleRate
                guard inputRate.isFinite, inputRate > 0, buffer.format.channelCount > 0 else { return }
                if converter?.inputFormat != buffer.format {
                    converter = AVAudioConverter(from: buffer.format, to: format)
                }
                guard let converter else { return }
                let scaled = ceil(Double(buffer.frameLength) * format.sampleRate / inputRate) + 64
                guard scaled.isFinite, scaled >= 1, scaled <= Double(AVAudioFrameCount.max) else { return }
                let requiredCapacity = AVAudioFrameCount(scaled)
                let output: AVAudioPCMBuffer
                if let existing = outputBuffer, existing.frameCapacity >= requiredCapacity {
                    output = existing
                } else {
                    guard let created = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: requiredCapacity) else { return }
                    outputBuffer = created
                    output = created
                }
                output.frameLength = 0
                // AVAudioConverter invokes its input block synchronously during convert.
                nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
                let status = converter.convert(to: output, error: nil) { _, status in
                    status.pointee = pending == nil ? .noDataNow : .haveData
                    defer { pending = nil }
                    return pending
                }
                guard status != .error, let channel = output.floatChannelData?[0] else {
                    self.converter = nil
                    self.outputBuffer = nil
                    return
                }
                let count = min(Int(output.frameLength), limit - samples.count)
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
            }
        }

        func finish() -> [Float] {
            lock.withLock {
                finished = true
                converter = nil
                outputBuffer = nil
                var result: [Float] = []
                swap(&result, &samples)
                return result
            }
        }
    }
}
