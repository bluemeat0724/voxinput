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
    private var lastLevel: TimeInterval = 0
    var onLevel: (@MainActor (Float) -> Void)?

    func start(interrupted: @escaping @MainActor @Sendable () -> Void) throws {
        let engine = AVAudioEngine()
        let capture = Capture()
        self.engine = engine
        self.capture = capture
        let id = UUID()
        recordingID = id
        restarts = 0
        lastLevel = 0
        capture.setLevelHandler { [weak self] rms in
            Task { @MainActor in
                guard let self, self.recordingID == id else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.lastLevel >= 0.1 else { return }
                self.lastLevel = now
                self.onLevel?(min(1, rms * 4))
            }
        }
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
            throw AudioInputError("没有可用的麦克风输入。")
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
        capture?.setLevelHandler(nil)
        capture = nil
        onLevel = nil
        return samples
    }

    nonisolated static func wav(_ samples: [Float]) -> Data {
        let byteCount = UInt32(samples.count * 2)
        let sampleRate = UInt32(AudioRecorder.sampleRate)
        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        append(36 + byteCount)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(byteCount)
        for sample in samples {
            let clipped = sample.isFinite ? min(1, max(-1, sample)) : 0
            append(Int16(clamping: Int((clipped * 32_768).rounded())))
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
              samples.dropFirst(1600).contains(where: { $0 < -0.2 }) else {
            throw AudioInputError("A microphone format change lost captured audio.")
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
    }

    private final class Capture: @unchecked Sendable {
        // The tap and stop path share only this lock-protected buffer and converter.
        private let lock = NSLock()
        private var converter: AVAudioConverter?
        private let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        private let limit = sampleRate * maxSeconds
        private var samples: [Float] = []
        private var finished = false
        private var levelHandler: (@Sendable (Float) -> Void)?

        func setLevelHandler(_ handler: (@Sendable (Float) -> Void)?) {
            lock.withLock { levelHandler = handler }
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.withLock {
                guard !finished, samples.count < limit, buffer.frameLength > 0 else { return }
                if converter?.inputFormat != buffer.format {
                    converter = AVAudioConverter(from: buffer.format, to: format)
                }
                guard let converter else { return }
                let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
                guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)) else { return }
                // AVAudioConverter invokes its input block synchronously during convert.
                nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
                let status = converter.convert(to: output, error: nil) { _, status in
                    status.pointee = pending == nil ? .noDataNow : .haveData
                    defer { pending = nil }
                    return pending
                }
                guard status != .error, let channel = output.floatChannelData?[0] else {
                    self.converter = nil
                    return
                }
                let count = min(Int(output.frameLength), limit - samples.count)
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
                if count > 0 {
                    var sum: Float = 0
                    for index in 0..<count {
                        let sample = channel[index]
                        sum += sample * sample
                    }
                    let rms = (sum / Float(count)).squareRoot()
                    levelHandler?(rms)
                }
            }
        }

        func finish() -> [Float] {
            lock.withLock {
                finished = true
                return samples
            }
        }
    }
}
